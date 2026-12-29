import ARKit
import CryptoKit
import Combine
import RoomPlan
import SwiftUI

struct MultiRoomCaptureFlowView: View {
    let identity: ScanIdentity
    let existingSession: ScanSessionResponse?
    let onFinished: (ScanSessionResponse, FloorPlan) -> Void
    let onError: (AppError, ScanSessionResponse?) -> Void
    let onGoBack: () -> Void

    @StateObject private var coordinator = MultiRoomCaptureCoordinator()
    @StateObject private var uploadProgress = UploadProgressCoordinator()
    @State private var isUploading = false
    @State private var uploadTask: Task<Void, Never>?
    @State private var didRequestStopRoom = false
    @State private var waitingToCool = false
    @State private var pauseAfterRoom = false
    @State private var pausedByUser = false
    @State private var phoneHot = false
    @State private var phoneCritical = false
    @State private var isFinishingUnit = false
    @State private var isDegenerateCapture = false
    @State private var showFinishConfirmation = false
    @State private var showMissingOpeningsPrompt = false
    @State private var showGapPrompt = false
    @State private var gapMessage = ""
    @State private var gapPromptShown = false
    @State private var smallRoom: SmallRoomCheck?
    @State private var showSmallRoomPrompt = false
    @State private var smallRoomAccepted = false
    @State private var smallRoomFinishing = false
    @State private var smallRoomFinishPhotos = false
    @State private var dropFinishedRoom = false
    @State private var namingAction: RoomNamingAction?
    @State private var gapTitle = ""
    @State private var gapHasHoles = false
    @State private var roomReplacements: [Int: String] = [:]
    @State private var existingRoomsForRescan: [FloorPlan.Room]?
    @State private var pendingRescan: PendingRescanChoice?
    @State private var rescanRoomIndex: Int?
    @State private var storedRescanResume: WalkthroughState?
    @State private var missingOpenings: CaptureLiveStats.MissingOpenings = .doorsAndWindows
    @State private var pendingFinishUnit = false
    @State private var photosForLastRoom = false
    @State private var partialRoomFailureMessage: String?
    @State private var showDoorwayStep = false
    @State private var showCapturedRoomsList = false
    @State private var showDiscardConfirmation = false
    @State private var showMultiFloorPrompt = false
    @State private var showHowToScan = false
    @State private var captureGroupId = UUID().uuidString
    @State private var capturedLocation: CaptureLocation?
    @State private var capturedHeadingDeg: Double?
    @State private var preUploadedSession: (session: ScanSessionResponse, floorPlan: FloorPlan)?
    @State private var earlyPlan: EarlyPlanUpload?
    @State private var earlyPlanTask: Task<Void, Never>?
    @State private var roomTypeGuessOn = RoomTypeGuessSettings.isEnabled
    @State private var showsLiveMesh = false
    @State private var liveMeshMissing = false
    @State private var didStart = false
    @State private var continueState = ContinueScanState()
    @State private var continueRooms: [FloorPlan.Room] = []
    @State private var loadedWorldMap: ARWorldMap?
    @State private var cameraDenied = CameraAccess.isDenied
    @State private var showCorrectionDialog = false
    @State private var showRoomNamePrompt = false
    @State private var rejectedGuessType: String?
    @State private var roomNameWatch = PromptShowWatch()
    @State private var customRoomName = ""
    @State private var capturedFloor: String = ""
    @State private var floorBeforePrompt: String = ""
    @State private var floorPromptAfterClimb: FloorChangeCheck.Direction?
    @State private var resumeOffer: WalkthroughState?
    @State private var showResumePrompt = false
    @State private var otherWalkthrough: WalkthroughState?
    @State private var showOtherWalkthroughPrompt = false
    @State private var photoCaptureContext: PhotoCaptureContext?
    @AppStorage(WalkthroughSettings.key) private var walkthroughStored = false
    private var walkthroughCaptureEnabled: Bool { WalkthroughSettings.isOn(walkthroughStored) }
    @AppStorage(PhotoTourSettings.afterRoomKey) private var photoTourAfterRoom = PhotoTourSettings.afterRoomDefault
    @AppStorage(TesterToolsSettings.key) private var testerTools = TesterToolsSettings.defaultValue
    @Environment(\.scenePhase) private var scenePhase

    private let client = ScanServiceClient()
    private let locationProvider = LocationProvider()
    private let headingProvider = HeadingProvider()

    @MainActor
    private func attemptContinueOrStart() async {
        guard let session = existingSession else {
            apply(.notAContinue)
            return
        }
        do {
            let plan = try await client.fetchSession(sessionId: session.id, accessToken: session.accessToken)
            if let target = ContinueRoute.joinTarget(rooms: plan.rooms, floor: session.defaultFloor) {
                continueRooms = plan.rooms
                apply(.targetFound(target))
            } else {
                apply(.notAContinue)
            }
        } catch {
            DiagnosticsLog.shared.record("Could not read the scan to continue: \(error.localizedDescription)", category: .error)
            apply(.notAContinue)
        }
    }

    @MainActor
    private func apply(_ event: ContinueScanState.Event) {
        let effects = continueState.handle(event)
        DiagnosticsLog.shared.record("Continue scan: \(event) -> \(continueState.phase)", category: .state)
        for effect in effects {
            perform(effect)
        }
    }

    @MainActor
    private func perform(_ effect: ContinueScanState.Effect) {
        switch effect {
        case .startScanning(let afterRelocalization):
            coordinator.start(afterRelocalization: afterRelocalization)
        case .lookForMap:
            guard let session = existingSession else {
                apply(.noMap)
                return
            }
            let groupIds = ContinueRoute.mapGroupIds(rooms: continueRooms, floor: session.defaultFloor)
            if let map = WorldMapStore.shared.latestMap(sessionId: session.id, groupIds: groupIds) {
                loadedWorldMap = map
                apply(.mapFound)
            } else {
                apply(.noMap)
            }
        case .startRelocalizing:
            if let map = loadedWorldMap {
                coordinator.startRelocalizing(with: map)
            } else {
                apply(.unavailable)
            }
        case .cancelRelocalization:
            coordinator.cancelRelocalization()
        }
    }

    @MainActor
    private func handleRelocalizationState() {
        switch coordinator.relocalizationState {
        case .idle, .relocalizing:
            break
        case .recognised:
            apply(.recognised)
        case .timedOut:
            apply(.timedOut)
        case .unavailable:
            apply(.unavailable)
        case .relocalizedButCaptureFailed:
            apply(.captureFailedAfterRelocalize)
        }
    }

    private var relocalizeStatus: RelocalizeStepView.Status {
        switch coordinator.relocalizationState {
        case .idle, .relocalizing: return .looking
        case .recognised: return .recognised
        case .timedOut: return .timedOut
        case .unavailable, .relocalizedButCaptureFailed: return .unavailable
        }
    }

    private var debugFakeCaptureActive: Bool {
        #if DEBUG
        FakeLidarMode.isEnabled
        #else
        false
        #endif
    }

    var body: some View {
        captureAlertsAndSheets(
            content
                .overlay {
                    if let storedChoice = storedRescanResume?.pendingRescan {
                        resolutionOverlay {
                            RescanChoiceSheet(
                                choice: PendingRescanChoice(candidates: storedChoice.candidates),
                                onReplace: { roomId in resolveRescan(replacing: roomId) },
                                onAddNew: { resolveRescan(replacing: nil) }
                            )
                        }
                    }
                }
                .onChange(of: coordinator.state) { _, state in
                    handle(state)
                }
                .onChange(of: capturedFloor, initial: true) { _, newValue in
                    coordinator.currentFloor = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .onChange(of: coordinator.capturedRooms.count) { _, _ in
                    persistWalkthroughProgress()
                }
                .onChange(of: coordinator.relocalizationState) { _, _ in
                    handleRelocalizationState()
                }
                .onChange(of: coordinator.cameraPause) { _, pause in
                    guard pause == .found else { return }
                    coordinator.cameraFoundHandled()
                    guard waitingToCool else { return }
                    waitingToCool = false
                    pausedByUser = false
                    startNextRoom()
                }
                .onChange(of: coordinator.floorChange) { _, change in
                    guard change != nil, coordinator.state == .scanning, !anyPromptShowing else { return }
                    openFloorChangePrompt()
                }
                .overlay {
                    if continueState.showsRelocalizeOverlay {
                        RelocalizeCountdownView(
                            status: relocalizeStatus,
                            totalSeconds: 45,
                            onSkip: { apply(.skip) },
                            onRetry: { apply(.retry) }
                        )
                    }
                }
        )
        .scanSafetyReminder()
        .portraitLocked()
    }

    @ViewBuilder
    private var content: some View {
        if !DeviceCapability.isRoomPlanSupported && !debugFakeCaptureActive {
            UnsupportedDeviceScreen(onGoBack: onGoBack)
        } else if DeviceCapability.isRoomPlanSupported && cameraDenied {
            CameraAccessDeniedScreen(onGoBack: onGoBack, onAccessRestored: { cameraDenied = false })
        } else if !DeviceCapability.isRoomPlanSupported && !isUploading {
            #if DEBUG
            VuuroCenterView {
                VuuroIconBadge(systemName: "wand.and.stars", tint: VuuroColor.accent, background: VuuroColor.accentSoft)
                Text("Debug: fake multi-room capture")
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(VuuroColor.textPrimary)
                Text("This device/simulator has no LiDAR. Tap Scan to generate 2-4 synthetic rooms and upload them to the configured Scan Service.")
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .foregroundStyle(VuuroColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                Button("Scan (fake data)") {
                    uploadTask = Task {
                        let exports = FakeCaptureGenerator.unit(roomCount: Int.random(in: 3...7))
                        if let result = await submitExports(exports) {
                            onFinished(result.session, result.floorPlan)
                        }
                    }
                }
                .accessibilityIdentifier("multiCapture.fakeScan")
                .buttonStyle(.vuuroPrimary)
                .padding(.top, 12)
                .frame(maxWidth: 340)
            }
            #else
            EmptyView()
            #endif
        } else if isFinishingUnit {
            MergingView(
                title: "Combining your rooms",
                subtitle: "Aligning floors and removing duplicate walls.",
                steps: mergeSteps,
                onCancel: { coordinator.cancelMerge() }
            )
        } else if isUploading {
            UploadingView(
                coordinator: uploadProgress,
                onPause: { uploadTask?.cancel() }
            )
        } else {
            captureScreen
        }
    }

    @ViewBuilder
    private var captureScreen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack {
                    MultiRoomCaptureScreen(coordinator: coordinator, liveMesh: showsLiveMesh)
                        .ignoresSafeArea(edges: .top)

                    if isDegenerateCapture {
                        resolutionOverlay {
                            DegenerateCaptureView {
                                isDegenerateCapture = false
                                pauseAfterRoom = false
                                if LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState) {
                                    DiagnosticsLog.shared.record("Rescan held: the phone is \(LidarHeatPlan.name(ProcessInfo.processInfo.thermalState.rawValue))", category: .state)
                                    phoneHot = true
                                    phoneCritical = LidarHeatPlan.endsRoom(ProcessInfo.processInfo.thermalState)
                                    waitingToCool = true
                                } else {
                                    coordinator.start()
                                }
                            }
                        }
                    } else if let partialRoomFailureMessage {
                        resolutionOverlay {
                            PartialRoomChoiceView(
                                message: partialRoomFailureMessage,
                                sizeLimitReached: coordinator.hitSceneSizeLimit,
                                onKeepAndFinish: {
                                    self.partialRoomFailureMessage = nil
                                    if !coordinator.keepPendingPartialRoom() {
                                        coordinator.discardPendingPartialRoom()
                                    }
                                    pendingFinishUnit = true
                                    continueAfterRoomResolved()
                                },
                                onKeep: {
                                    self.partialRoomFailureMessage = nil
                                    let kept = coordinator.keepPendingPartialRoom()
                                    if kept {
                                        Task { await beginPhotoStepOrContinue() }
                                    } else {
                                        VuuroToast.shared.show(vuuroLocalized("This room's outline was too small or flat to keep, so it was discarded."))
                                        continueAfterRoomResolved()
                                    }
                                },
                                onDiscard: {
                                    self.partialRoomFailureMessage = nil
                                    coordinator.discardPendingPartialRoom()
                                    continueAfterRoomResolved()
                                },
                                onDiscardAndFinish: discardAndFinishAction
                            )
                        }
                    } else if waitingToCool {
                        resolutionOverlay {
                            CoolDownStepView(
                                hot: phoneHot,
                                critical: phoneCritical,
                                pausedByUser: pausedByUser,
                                camera: coordinator.cameraPause,
                                warning: coordinator.pauseWarning,
                                onNextRoom: {
                                    if phoneHot {
                                        DiagnosticsLog.shared.record("Carried on while the phone is \(LidarHeatPlan.name(ProcessInfo.processInfo.thermalState.rawValue))", category: .state)
                                    }
                                    if coordinator.cameraPause == .paused || coordinator.cameraPause == .lost {
                                        coordinator.resumeCamera()
                                        return
                                    }
                                    waitingToCool = false
                                    pausedByUser = false
                                    DiagnosticsLog.shared.record("Next room started after the pause", category: .state)
                                    startNextRoom()
                                },
                                onStopFinding: {
                                    coordinator.stopFinding()
                                },
                                onFinishUnit: {
                                    coordinator.stopFinding()
                                    waitingToCool = false
                                    pausedByUser = false
                                    pendingFinishUnit = true
                                    continueAfterRoomResolved()
                                }
                            )
                        }
                    } else if showDoorwayStep {
                        resolutionOverlay {
                            DoorwayStepView(
                                onStart: {
                                    showDoorwayStep = false
                                    coordinator.start(entryDoorway: coordinator.currentCameraPosition())
                                },
                                onSkip: {
                                    showDoorwayStep = false
                                    coordinator.start()
                                }
                            )
                        }
                    } else if didRequestStopRoom {
                        ProgressView(coordinator.buildingRoom && phoneHot ? vuuroLocalized("Building the room. The phone is hot, so this can take up to a minute. Keep the app open.") : vuuroLocalized("Finishing room…"))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else if coordinator.state == .scanning {
                        multiCaptureOverlay
                    }
                }
                multiCaptureBottomChrome
                    .opacity(showsMultiCaptureChrome ? 1 : 0)
                    .allowsHitTesting(showsMultiCaptureChrome)
            }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            if let stored = WalkthroughStore.load(),
               stored.identity == identity,
               stored.session?.id == existingSession?.id,
               let storedGid = stored.captureGroupId {
                captureGroupId = storedGid
            }
            capturedFloor = (existingSession?.defaultFloor ?? identity.floor ?? "")
            Task { capturedLocation = await locationProvider.currentLocation() }
            Task { capturedHeadingDeg = await headingProvider.currentHeadingDeg() }
            if let stored = WalkthroughStore.load(),
               stored.identity == identity,
               stored.session?.id == existingSession?.id,
               !stored.rooms.isEmpty {
                resumeOffer = stored
                showResumePrompt = true
            } else if let stored = WalkthroughStore.load(), !stored.rooms.isEmpty {
                otherWalkthrough = stored
                showOtherWalkthroughPrompt = true
            } else {
                Task { await attemptContinueOrStart() }
            }
        }
        .onChange(of: coordinator.cameraFeedMissing) { _, missing in
            guard missing else { return }
            onError(AppError(site: .captureFailed, underlying: PlainError(message: vuuroLocalized("The camera didn't start. Close any other app using the camera, then tap Try again. Rooms you already finished are kept."))), existingSession)
        }
        .onReceive(coordinator.lidarRecorder.status.$meshUnavailable) { unavailable in
            liveMeshMissing = unavailable
            guard unavailable, showsLiveMesh, showsMultiCaptureChrome else { return }
            VuuroToast.shared.show(vuuroLocalized(LidarRecordingStatus.meshUnavailableText), duration: 6)
        }
        .onReceive(coordinator.lidarRecorder.status.$tooHot) { tooHot in
            guard tooHot, showsMultiCaptureChrome else { return }
            DiagnosticsLog.shared.record("Room finished on its own: the phone is critically hot", category: .state)
            VuuroToast.shared.show(vuuroLocalized("The phone is too hot, so this room is finished now. Let it cool down before the next room."), duration: 6)
            saveCurrentRoomForHeat()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).receive(on: RunLoop.main)) { _ in
            phoneHot = LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState)
            phoneCritical = LidarHeatPlan.endsRoom(ProcessInfo.processInfo.thermalState)
        }
        .task(id: didRequestStopRoom) {
            guard didRequestStopRoom else { return }
            var waited = 0
            var noted = false
            while waited < Self.stopRoomWaitSeconds || (coordinator.buildingRoom && waited < Self.stopRoomBuildWaitSeconds) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, didRequestStopRoom, coordinator.state == .scanning else { return }
                waited += 1
                if waited == Self.stopRoomWaitSeconds, coordinator.buildingRoom, !noted {
                    noted = true
                    DiagnosticsLog.shared.record("Save & next / Finish: RoomPlan ended but the room is still being built after \(waited)s, waiting up to \(Self.stopRoomBuildWaitSeconds)s", category: .state)
                }
            }
            DiagnosticsLog.shared.record("Save & next / Finish got no room within \(waited)s, building \(coordinator.buildingRoom), surfacing an error instead of spinning", category: .error)
            didRequestStopRoom = false
            onError(AppError(site: .captureFailed, underlying: PlainError(message: vuuroLocalized("Finishing this room took too long. Rooms you already finished are kept. Tap Try again to pick up from there."))), existingSession)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background, coordinator.state == .scanning {
                DiagnosticsLog.shared.record(
                    "App backgrounded mid-scan (multi-room), ARKit/RoomPlan behavior here is unverified.",
                    category: .state
                )
            }
        }
        .captureInterruptionWarnings(isScanning: coordinator.state == .scanning)
        if let photoCaptureContext {
            RoomPhotoCaptureOverlay(
                coordinator: photoCaptureContext.coordinator,
                onSkip: {
                    Task { await finishPhotoStepAndContinue() }
                },
                onFinish: {
                    Task { await finishPhotoStepAndContinue() }
                }
            )
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func captureAlertsAndSheets<Content: View>(_ base: Content) -> some View {
        base
            .alert("Resume your walkthrough?", isPresented: $showResumePrompt, presenting: resumeOffer) { offer in
                Button("Upload \(offer.rooms.count) saved room\(offer.rooms.count == 1 ? "" : "s")") {
                    resumeFromStoredState(offer)
                }
                .accessibilityIdentifier("multiCapture.resumeStored")
                Button("Discard and start new scan", role: .destructive) {
                    WalkthroughStore.clear()
                    resumeOffer = nil
                    coordinator.start()
                }
                .accessibilityIdentifier("multiCapture.startFresh")
            } message: { offer in
                Text("\(offer.rooms.count) room\(offer.rooms.count == 1 ? " was" : "s were") saved from a walkthrough that was interrupted. Upload them as they are, or discard them to start a new scan.")
            }
            .alert("Another walkthrough is saved", isPresented: $showOtherWalkthroughPrompt, presenting: otherWalkthrough) { other in
                Button("Keep it and go back", role: .cancel) {
                    otherWalkthrough = nil
                    onGoBack()
                }
                .accessibilityIdentifier("multiCapture.keepOtherWalkthrough")
                Button("Discard it and start this scan", role: .destructive) {
                    WalkthroughStore.clear()
                    otherWalkthrough = nil
                    Task { await attemptContinueOrStart() }
                }
                .accessibilityIdentifier("multiCapture.discardOtherWalkthrough")
            } message: { other in
                Text("\(other.identity.placeName) has \(other.rooms.count) room(s) saved from an interrupted walkthrough. Starting this scan replaces them. Go back and open it from the home screen to keep them.")
            }
            .sheet(isPresented: $showHowToScan) {
                ScanInstructionsView(
                    type: .multi,
                    primaryLabel: "Back to scanning",
                    onPrimary: { showHowToScan = false },
                    onClose: { showHowToScan = false }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(VuuroMetrics.sheetRadius)
            }
            .alert("Discard this scan?", isPresented: $showDiscardConfirmation) {
                Button("Discard", role: .destructive) {
                    DiagnosticsLog.shared.record("Scan discarded: multi-room, \(coordinator.capturedRooms.count) room(s) saved", category: .state)
                    roomNameWatch.cancel()
                    discardEarlyPlan()
                    WalkthroughStore.clear()
                    onGoBack()
                }
                .accessibilityIdentifier("multiCapture.discardConfirm")
                Button("Keep scanning", role: .cancel) {
                    DiagnosticsLog.shared.record("Discard scan: kept scanning", category: .state)
                }
                    .accessibilityIdentifier("multiCapture.keepScanning")
            } message: {
                Text("\(coordinator.capturedRooms.count) room(s) captured so far will be lost.")
            }
            .alert("Finish this unit?", isPresented: $showFinishConfirmation) {
                Button("Finish") {
                    requestFinishUnit(photos: false)
                }
                .accessibilityIdentifier("multiCapture.finishConfirm")
                if !PhotoTourSettings.showsStep(photosAfterRoom: photoTourAfterRoom, walkthrough: walkthroughCaptureEnabled) {
                    Button("Take photos for the tour, then finish") {
                        requestFinishUnit(photos: true)
                    }
                    .accessibilityIdentifier("multiCapture.finishWithPhotos")
                }
                Button("Keep scanning", role: .cancel) {}
                    .accessibilityIdentifier("multiCapture.finishKeepScanning")
            } message: {
                Text(verbatim: finishUnitMessage)
            }
            .alert(missingOpenings.alertTitle, isPresented: $showMissingOpeningsPrompt) {
                Button("Scan more", role: .cancel) {
                    DiagnosticsLog.shared.record("Missing openings prompt: kept scanning", category: .state)
                }
                .accessibilityIdentifier("multiCapture.missingOpenings.scanMore")
                Button("Save anyway") {
                    DiagnosticsLog.shared.record("Missing openings prompt: saved anyway", category: .state)
                    Task { @MainActor in
                        await GapPromptTiming.waitForAlertToClose()
                        requestSaveCurrentRoom()
                    }
                }
                .accessibilityIdentifier("multiCapture.missingOpenings.saveAnyway")
            } message: {
                Text(verbatim: missingOpenings.alertMessage)
            }
            .alert("Is this a room?", isPresented: $showSmallRoomPrompt) {
                Button("Keep scanning", role: .cancel) {
                    DiagnosticsLog.shared.record("Small room prompt: kept scanning", category: .state)
                }
                .accessibilityIdentifier("multiCapture.smallRoom.keepScanning")
                Button("Keep it") {
                    DiagnosticsLog.shared.record("Small room prompt: room kept", category: .state)
                    smallRoomAccepted = true
                    Task { @MainActor in
                        await GapPromptTiming.waitForAlertToClose()
                        if smallRoomFinishing {
                            requestFinishUnit(photos: smallRoomFinishPhotos)
                        } else {
                            requestSaveCurrentRoom()
                        }
                    }
                }
                .accessibilityIdentifier("multiCapture.smallRoom.keep")
                Button("Leave it out", role: .destructive) {
                    leaveCurrentRoomOut()
                }
                .accessibilityIdentifier("multiCapture.smallRoom.leaveOut")
            } message: {
                Text(verbatim: smallRoom?.message(vuuroLocalized) ?? "")
            }
            .alert(gapTitle, isPresented: $showGapPrompt) {
                Button("Keep scanning", role: .cancel) {
                    gapPromptShown = false
                    DiagnosticsLog.shared.record("Missing parts prompt: kept scanning", category: .state)
                }
                .accessibilityIdentifier("multiCapture.gaps.scanMore")
                if gapHasHoles, !showsLiveMesh {
                    Button("Show the holes") {
                        gapPromptShown = false
                        showsLiveMesh = true
                        VuuroToast.shared.show(vuuroLocalized(VuuroLiveMeshPill.toast(isOn: true)))
                        DiagnosticsLog.shared.record("Missing parts prompt: live mesh turned on to show the holes", category: .state)
                    }
                    .accessibilityIdentifier("multiCapture.gaps.showHoles")
                }
                Button("Save anyway") {
                    DiagnosticsLog.shared.record("Missing parts prompt: saved anyway", category: .state)
                    nameThen(.save)
                }
                .accessibilityIdentifier("multiCapture.gaps.saveAnyway")
            } message: {
                Text(verbatim: gapMessage)
            }
            .confirmationDialog(
                "What kind of room is this?",
                isPresented: $showCorrectionDialog,
                titleVisibility: .visible
            ) {
                ForEach(RoomTypeClassifier.allTypes.filter { $0 != rejectedGuessType }, id: \.self) { type in
                    Button(RoomTypeClassifier.displayName(for: type)) {
                        coordinator.rejectRoomTypeGuess(correctedTo: type)
                    }
                    .accessibilityIdentifier("multiCapture.roomType.\(type)")
                }
                Button("Type a name…") {
                    customRoomName = ""
                    showRoomNamePrompt = true
                }
                .accessibilityIdentifier("multiCapture.roomType.customName")
                Button("Other") {
                    coordinator.rejectRoomTypeGuess(correctedTo: "other")
                    customRoomName = ""
                    showRoomNamePrompt = true
                }
                .accessibilityIdentifier("multiCapture.roomType.other")
                Button("Not sure", role: .cancel) {
                    coordinator.rejectRoomTypeGuess(correctedTo: nil)
                }
                .accessibilityIdentifier("multiCapture.roomType.notSure")
            }
            .alert("Name this room", isPresented: $showRoomNamePrompt) {
                TextField("e.g. Study, Utility room", text: $customRoomName)
                    .accessibilityIdentifier("multiCapture.roomNameField")
                    .textInputAutocapitalization(.words)
                Button("Save") {
                    coordinator.nameRoom(customRoomName)
                }
                .accessibilityIdentifier("multiCapture.roomNameSave")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The name is used for this room in the plan and the PDF.")
            }
            .sheet(item: $namingAction) { action in
                RoomNameSheet(
                    title: String(format: vuuroLocalized("What is room %lld?"), coordinator.capturedRooms.count + 1),
                    initial: RoomNameChoice.initialSelection(confirmed: nil, guess: coordinator.liveRoomTypeGuess?.type),
                    onSave: { choice in
                        applyRoomName(choice)
                        namingAction = nil
                        runAfterNaming(action)
                    },
                    onSkip: {
                        DiagnosticsLog.shared.record("Room name skipped: room \(coordinator.capturedRooms.count + 1)", category: .state)
                        namingAction = nil
                        runAfterNaming(action)
                    }
                )
                .presentationDetents([.medium, .large])
                .onAppear { roomNameWatch.shown("Room name question: multi-room") }
            }
            .sheet(isPresented: $showCapturedRoomsList) {
                CapturedRoomsListView(coordinator: coordinator)
            }
            .alert("Which floor?", isPresented: $showMultiFloorPrompt) {
                TextField("e.g. Attic, 1st floor", text: $capturedFloor)
                    .accessibilityIdentifier("multiCapture.floorField")
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                Button("Save") {
                    let fromClimb = floorPromptAfterClimb != nil
                    floorPromptAfterClimb = nil
                    guard FloorValidation.isValid(capturedFloor) else {
                        if fromClimb {
                            capturedFloor = floorBeforePrompt
                        }
                        return
                    }
                    if fromClimb {
                        DiagnosticsLog.shared.record("Floor changed after the phone moved to another floor: \(floorBeforePrompt) to \(capturedFloor)", category: .state)
                    }
                    Task { await persistMultiFloor() }
                }
                .accessibilityIdentifier("multiCapture.floorSave")
                Button(vuuroLocalized(floorPromptAfterClimb == nil ? "Cancel" : "Same floor"), role: .cancel) {
                    if floorPromptAfterClimb != nil {
                        DiagnosticsLog.shared.record("Floor kept as \(floorBeforePrompt) after the phone moved \(floorPromptAfterClimb?.rawValue ?? "")", category: .state)
                    }
                    floorPromptAfterClimb = nil
                    capturedFloor = floorBeforePrompt
                }
                .accessibilityIdentifier("multiCapture.floorCancel")
            } message: {
                Text(floorPromptMessage)
            }
            .sheet(item: $pendingRescan) { choice in
                RescanChoiceSheet(
                    choice: choice,
                    onReplace: { roomId in resolveRescan(replacing: roomId) },
                    onAddNew: { resolveRescan(replacing: nil) }
                )
            }
            .alert("This phone doesn't have the map of the first scan", isPresented: Binding(
                get: { continueState.showsNoMapNotice },
                set: { _ in }
            )) {
                Button("Start scanning") {
                    apply(.noMapAcknowledged)
                }
                .accessibilityIdentifier("multiCapture.noMapStart")
            } message: {
                Text("It was scanned on another phone, or the app was reinstalled. New rooms will be added as their own section and you can place them by hand afterwards.")
            }
    }

    @MainActor
    private func persistMultiFloor() async {
        guard let session = existingSession ?? preUploadedSession?.session else { return }
        let trimmed = capturedFloor.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await client.setDefaultFloor(
                sessionId: session.id,
                accessToken: session.accessToken,
                floor: trimmed.isEmpty ? nil : trimmed
            )
            capturedFloor = trimmed
            ScanHistoryStore.shared.updateFloor(sessionId: session.id, floor: trimmed.isEmpty ? nil : trimmed)
        } catch is CancellationError {
        } catch {
            DiagnosticsLog.shared.record("Failed to update default floor (multi-room): \(error.localizedDescription)", category: .error)
            capturedFloor = floorBeforePrompt
            VuuroToast.shared.show(vuuroLocalized("Couldn't save the floor change"))
        }
    }



    @MainActor
    private func persistWalkthroughProgress() {
        guard !isFinishingUnit else { return }
        guard !coordinator.capturedRooms.isEmpty else {
            WalkthroughStore.clear()
            return
        }
        var pending: [(export: RoomPlanCaptureExport, floor: String, isRescanTarget: Bool)] = []
        for (index, room) in coordinator.capturedRooms.enumerated() {
            let confirmation = coordinator.roomTypeConfirmations.indices.contains(index) ? coordinator.roomTypeConfirmations[index] : nil
            let walkPath = coordinator.roomWalkPaths.indices.contains(index) ? coordinator.roomWalkPaths[index] : nil
            var export = CapturedRoomExporter.export(
                room,
                roomTypeConfirmation: confirmation,
                walkPath: walkPath,
                headingDeg: capturedHeadingDeg
            )
            export.structureOriginM = CapturedStructureExporter.structureOriginM(for: export)
            export.entryDoorwayM = coordinator.roomEntryDoorways.indices.contains(index) ? coordinator.roomEntryDoorways[index] : nil
            export.headroomShare = coordinator.headroomShare(forRoomAt: index)
            export.headroomGrid = coordinator.headroomGrid(forRoomAt: index)
            if let joinId = continueState.joinTargetGroupId {
                export.joinedToGroupId = joinId
            }
            export.replacesRoomId = roomReplacements[index]
            pending.append((
                export: export,
                floor: coordinator.floor(forRoomAt: index),
                isRescanTarget: index == rescanRoomIndex
            ))
        }
        let rescanCandidates = pendingRescan?.candidates
        let identitySnapshot = identity
        let sessionSnapshot = existingSession ?? preUploadedSession?.session
        let earlySnapshot = existingSession == nil ? earlyPlan?.session : nil
        let earlyKeysSnapshot = existingSession == nil ? earlyPlan?.roomKeys : nil
        let groupId = captureGroupId
        Task.detached(priority: .utility) {
            var storedRooms: [WalkthroughState.StoredRoom] = []
            var storedRescan: StoredRescanChoice?
            for (index, item) in pending.enumerated() {
                let data: Data
                do {
                    data = try JSONEncoder().encode(item.export.withFiniteValues().export)
                } catch {
                    DiagnosticsLog.shared.record("Room \(index + 1) was left out of the saved walkthrough, it could not be encoded: \(error.localizedDescription)", category: .error)
                    continue
                }
                if item.isRescanTarget, let rescanCandidates {
                    storedRescan = StoredRescanChoice(roomIndex: storedRooms.count, candidates: rescanCandidates)
                }
                storedRooms.append(WalkthroughState.StoredRoom(
                    exportJSON: data,
                    floor: item.floor.isEmpty ? nil : item.floor,
                    label: "Room \(index + 1)"
                ))
            }
            guard !storedRooms.isEmpty else { return }
            let state = WalkthroughState(
                identity: identitySnapshot,
                session: sessionSnapshot,
                rooms: storedRooms,
                startedAt: Date(),
                pendingRescan: storedRescan,
                captureGroupId: groupId,
                earlySession: earlySnapshot,
                earlyRoomKeys: earlyKeysSnapshot
            )
            WalkthroughStore.save(state)
        }
    }

    @MainActor
    private func resumeFromStoredState(_ state: WalkthroughState) {
        resumeOffer = nil
        if let choice = state.pendingRescan, state.rooms.indices.contains(choice.roomIndex) {
            storedRescanResume = state
            DiagnosticsLog.shared.record("Resumed walkthrough asks again whether room \(choice.roomIndex + 1) replaces an earlier room", category: .info)
            return
        }
        var storedPairs: [(export: RoomPlanCaptureExport, floor: String?)] = []
        var droppedRoomCount = 0
        for stored in state.rooms {
            if let export = try? JSONDecoder().decode(RoomPlanCaptureExport.self, from: stored.exportJSON) {
                storedPairs.append((export: export, floor: stored.floor))
            } else {
                droppedRoomCount += 1
            }
        }
        if droppedRoomCount > 0 {
            DiagnosticsLog.shared.record(
                "Saved walkthrough had \(droppedRoomCount) of \(state.rooms.count) room(s) that could not be decoded; refusing to resume to avoid silent loss",
                category: .error
            )
            WalkthroughStore.clear()
            VuuroToast.shared.show(vuuroLocalized("Couldn't read the saved rooms. Start a new walkthrough"))
            coordinator.start()
            return
        }
        let exports = storedPairs.map { $0.export }
        let storedFloors = storedPairs.map { $0.floor }
        guard !exports.isEmpty else {
            DiagnosticsLog.shared.record("Saved walkthrough could not be read, starting a new scan", category: .error)
            WalkthroughStore.clear()
            VuuroToast.shared.show(vuuroLocalized("Couldn't read the saved rooms"))
            coordinator.start()
            return
        }
        if let storedFloor = state.rooms.last?.floor {
            capturedFloor = storedFloor
        }
        if let earlySession = state.earlySession, existingSession == nil {
            if let storedGroup = state.captureGroupId {
                captureGroupId = storedGroup
            }
            let early = EarlyPlanUpload(session: earlySession, floorPlan: nil, uploadedAreas: [], roomKeys: state.earlyRoomKeys ?? [:])
            DiagnosticsLog.shared.record("Resumed walkthrough finishes into the scan created for the early floor plan", category: .info)
            uploadTask = Task {
                uploadProgress.begin(roomLabels: roomLabels(for: exports))
                guard let result = await replaceEarlyPlan(early, exports: exports, floors: storedFloors) else { return }
                await uploadTourPhotosThenFinish(session: result.session, floorPlan: result.floorPlan)
            }
            return
        }
        uploadTask = Task {
            let labels = roomLabels(for: exports)
            uploadProgress.begin(roomLabels: labels)
            guard let result = await submitExports(exports, floors: storedFloors) else { return }
            await uploadTourPhotosThenFinish(session: result.session, floorPlan: result.floorPlan)
        }
    }

    private var roomHintText: String {
        let number = coordinator.capturedRooms.count + 1
        if let guess = coordinator.liveRoomTypeGuess {
            return String(format: vuuroLocalized("Room %lld · %@"), number, RoomTypeClassifier.displayName(for: guess.type))
        }
        return String(format: vuuroLocalized("Scanning room %lld"), number)
    }

    private func askIfSmallRoom(finishing: Bool, photos: Bool) -> Bool {
        guard !smallRoomAccepted,
              let check = SmallRoomCheck.check(areaM2: coordinator.liveStats.areaM2, seconds: coordinator.lidarRecorder.roomSeconds) else { return false }
        smallRoom = check
        smallRoomFinishing = finishing
        smallRoomFinishPhotos = photos
        DiagnosticsLog.shared.record("Small room prompt shown: room \(coordinator.capturedRooms.count + 1), \(check.logLine())", category: .state)
        Task { @MainActor in
            await GapPromptTiming.waitForAlertToClose()
            showSmallRoomPrompt = true
        }
        return true
    }

    private func requestFinishUnit(photos: Bool) {
        if askIfSmallRoom(finishing: true, photos: photos) { return }
        nameThen(.finish(photos: photos))
    }

    private func nameThen(_ action: RoomNamingAction) {
        guard coordinator.needsRoomName else {
            run(action)
            return
        }
        DiagnosticsLog.shared.record("Room name asked: room \(coordinator.capturedRooms.count + 1), guess \(coordinator.liveRoomTypeGuess?.type ?? "none")", category: .state)
        Task { @MainActor in
            await GapPromptTiming.waitForAlertToClose()
            namingAction = action
            roomNameWatch.asked("Room name question: multi-room") {
                DiagnosticsLog.shared.record("Room name skipped: room \(coordinator.capturedRooms.count + 1), the question did not appear", category: .state)
                namingAction = nil
                runAfterNaming(action)
            }
        }
    }

    private func runAfterNaming(_ action: RoomNamingAction) {
        Task { @MainActor in
            await GapPromptTiming.waitForAlertToClose()
            run(action)
        }
    }

    private func run(_ action: RoomNamingAction) {
        switch action {
        case .save:
            saveCurrentRoom()
        case .finish(let photos):
            finishUnitNow(photos: photos)
        }
    }

    private func applyRoomName(_ choice: RoomNameChoice) {
        switch choice {
        case .type(let type):
            if type == coordinator.liveRoomTypeGuess?.type {
                coordinator.confirmRoomTypeGuess()
            } else {
                coordinator.rejectRoomTypeGuess(correctedTo: type)
            }
        case .several, .custom:
            coordinator.nameRoom(choice.confirmedValue)
        }
        DiagnosticsLog.shared.record("Room named after the scan: room \(coordinator.capturedRooms.count + 1), \(choice.logText)", category: .state)
    }

    private func finishUnitNow(photos: Bool) {
        smallRoomAccepted = false
        photosForLastRoom = photos
        pendingFinishUnit = true
        didRequestStopRoom = true
        coordinator.stopCurrentRoom()
    }

    private func leaveCurrentRoomOut() {
        DiagnosticsLog.shared.record("Small room prompt: room \(coordinator.capturedRooms.count + 1) left out\(smallRoomFinishing ? ", finishing the unit" : "")", category: .state)
        dropFinishedRoom = true
        smallRoomAccepted = false
        photosForLastRoom = false
        if smallRoomFinishing {
            pendingFinishUnit = true
        }
        didRequestStopRoom = true
        gapPromptShown = false
        coordinator.stopCurrentRoom()
    }

    private func requestSaveCurrentRoom() {
        if askIfSmallRoom(finishing: false, photos: false) { return }
        let report = coordinator.lidarRecorder.coverage.gapReport().adding(look: coordinator.lookCheck)
        if !report.isEmpty, !gapPromptShown {
            gapPromptShown = true
            gapTitle = report.title(vuuroLocalized)
            gapMessage = report.message(vuuroLocalized)
            gapHasHoles = report.hasHoles
            showGapPrompt = true
            DiagnosticsLog.shared.record("Missing parts prompt shown: \(report.logLine())", category: .state)
            return
        }
        nameThen(.save)
    }

    private var anyPromptShowing: Bool {
        showMultiFloorPrompt || showFinishConfirmation || showMissingOpeningsPrompt || showGapPrompt || showSmallRoomPrompt
            || pendingRescan != nil || showDoorwayStep || showCapturedRoomsList || showDiscardConfirmation || showHowToScan
            || showCorrectionDialog || showRoomNamePrompt || showResumePrompt || showOtherWalkthroughPrompt
    }

    private var floorPromptMessage: String {
        switch floorPromptAfterClimb {
        case .up:
            return vuuroLocalized("You went up to another floor. Type its name, for example 1st floor, so these rooms go on their own plan.")
        case .down:
            return vuuroLocalized("You went down to another floor. Type its name, for example Ground floor, so these rooms go on their own plan.")
        case nil:
            return vuuroLocalized("Applies to this room and to the next rooms you scan in this session, until you change it.")
        }
    }

    private func openFloorChangePrompt() {
        floorPromptAfterClimb = coordinator.floorChange
        coordinator.dismissFloorChange()
        floorBeforePrompt = capturedFloor
        capturedFloor = ""
        showMultiFloorPrompt = true
        DiagnosticsLog.shared.record("New floor question shown, phone moved \(floorPromptAfterClimb?.rawValue ?? "")", category: .state)
    }

    private func saveCurrentRoom() {
        if coordinator.floorChange != nil {
            openFloorChangePrompt()
            return
        }
        if !FloorValidation.isValid(capturedFloor) {
            floorBeforePrompt = capturedFloor
            showMultiFloorPrompt = true
            return
        }
        didRequestStopRoom = true
        gapPromptShown = false
        smallRoomAccepted = false
        coordinator.stopCurrentRoom()
    }

    private func saveCurrentRoomForHeat() {
        if !FloorValidation.isValid(capturedFloor) {
            capturedFloor = FloorValidation.fallback([existingSession?.defaultFloor, identity.floor])
            DiagnosticsLog.shared.record("Room finished for heat without asking the floor, floor \(capturedFloor.isEmpty ? "left empty" : "taken from the scan setup")", category: .state)
        }
        didRequestStopRoom = true
        gapPromptShown = false
        coordinator.stopCurrentRoom()
    }

    private var finishUnitMessage: String {
        var base = vuuroLocalized("The room you are scanning now is included. Then all rooms are merged into one plan and uploaded.")
        if let missing = coordinator.liveStats.missingOpenings {
            base += " " + missing.finishNote
        }
        let report = coordinator.lidarRecorder.coverage.gapReport().adding(look: coordinator.lookCheck)
        if !report.isEmpty {
            base += "\n\n" + report.message(vuuroLocalized)
        }
        return base
    }

    private func saveAndNext(pause: Bool) {
        pauseAfterRoom = pause
        DiagnosticsLog.shared.record("\(pause ? "Pause" : "Save & next") tapped: room \(coordinator.capturedRooms.count + 1), openings \(coordinator.liveStats.missingOpenings?.logName ?? "found"), live \(coordinator.liveStats.walls) walls, \(String(format: "%.2f", coordinator.liveStats.areaM2)) m²", category: .state)
        if let missing = coordinator.liveStats.missingOpenings {
            missingOpenings = missing
            showMissingOpeningsPrompt = true
            DiagnosticsLog.shared.record("Missing openings prompt shown: room \(coordinator.capturedRooms.count + 1), \(missing.logName)", category: .state)
        } else {
            requestSaveCurrentRoom()
        }
    }

    private var showsMultiCaptureChrome: Bool {
        coordinator.state == .scanning && !isDegenerateCapture && partialRoomFailureMessage == nil && !didRequestStopRoom
    }

    private var multiCaptureBottomChrome: some View {
        VStack(spacing: 12) {
            VuuroLiveStatsRow(stats: coordinator.liveStats)
            HStack(spacing: 10) {
                VuuroFinishRoomButton(label: "Save & next") {
                    saveAndNext(pause: false)
                }
                .accessibilityIdentifier("multiCapture.saveAndNext")

                if !coordinator.capturedRooms.isEmpty {
                    VuuroRoomsButton(count: coordinator.capturedRooms.count) {
                        showCapturedRoomsList = true
                    }
                    .accessibilityIdentifier("multiCapture.rooms")

                    VuuroFinishSecondaryButton(label: "Finish") {
                        DiagnosticsLog.shared.record("Finish tapped: multi-room, \(coordinator.capturedRooms.count) room(s) saved", category: .state)
                        showFinishConfirmation = true
                    }
                    .accessibilityIdentifier("multiCapture.finish")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    private var multiCaptureOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VuuroCaptureCircleButton(
                    systemName: "xmark",
                    accessibilityLabel: "Discard scan"
                ) {
                    DiagnosticsLog.shared.record("Discard scan asked: multi-room", category: .state)
                    showDiscardConfirmation = true
                }
                .accessibilityIdentifier("multiCapture.cancel")
                Spacer(minLength: 0)
                VuuroLiveMeshPill(isOn: showsLiveMesh, noMesh: liveMeshMissing) {
                    showsLiveMesh.toggle()
                    if showsLiveMesh && coordinator.lidarRecorder.status.meshUnavailable {
                        VuuroToast.shared.show(vuuroLocalized(LidarRecordingStatus.meshUnavailableText), duration: 6)
                    } else {
                        VuuroToast.shared.show(vuuroLocalized(VuuroLiveMeshPill.toast(isOn: showsLiveMesh)))
                    }
                }
                .accessibilityIdentifier("multiCapture.liveMesh")
                VuuroCaptureTogglePill(isOn: roomTypeGuessOn) {
                    roomTypeGuessOn.toggle()
                    RoomTypeGuessSettings.isEnabled = roomTypeGuessOn
                    DiagnosticsLog.shared.record("Room type guessing turned \(roomTypeGuessOn ? "on" : "off"): multi-room", category: .state)
                    VuuroToast.shared.show(vuuroLocalized(roomTypeGuessOn ? "Room-type guessing on" : "Room-type guessing off"))
                }
                .accessibilityIdentifier("multiCapture.roomTypeGuessToggle")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            HStack {
                ScanHowToChip { showHowToScan = true }
                    .accessibilityIdentifier("multiCapture.howToScan")
                if testerTools && TesterToolsSettings.isAvailable {
                    ScanMarkChip {
                        VuuroToast.shared.show(vuuroLocalized(coordinator.lidarRecorder.markMoment() ? "Moment marked" : "Moment not saved. Try again."))
                    }
                    .accessibilityIdentifier("multiCapture.markMoment")
                }
                Spacer()
                Button {
                    saveAndNext(pause: true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Pause")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.4), in: Capsule())
                }
                .accessibilityIdentifier("multiCapture.pause")
                .buttonStyle(.plain)
                Button {
                    floorBeforePrompt = capturedFloor
                    showMultiFloorPrompt = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "building.2")
                            .font(.system(size: 11, weight: .semibold))
                        Text(capturedFloor.isEmpty ? vuuroLocalized("Set floor") : capturedFloor)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.4), in: Capsule())
                }
                .accessibilityIdentifier("multiCapture.floor")
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            if let tip = coordinator.roomPlanTip {
                Text(vuuroLocalized(tip))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.6), in: Capsule())
                    .padding(.top, 8)
                    .accessibilityIdentifier("multiCapture.roomPlanTip")
            }

            Spacer().frame(height: 12)

            HStack(alignment: .top, spacing: 0) {
                LidarScanSideGauges(status: coordinator.lidarRecorder.status)
                    .frame(width: ScanCoverageMapView.panelWidth, alignment: .topLeading)
                    .zIndex(1)
                Spacer(minLength: 8)
                VuuroScanRing(walls: coordinator.liveStats.walls)
                Spacer(minLength: 8)
                ScanCoverageMapView(tracker: coordinator.lidarRecorder.coverage)
                    .frame(width: ScanCoverageMapView.panelWidth, alignment: .topTrailing)
            }
            .padding(.horizontal, 12)

            LidarRecordingPausedBanner(status: coordinator.lidarRecorder.status)

            Spacer().frame(height: 14)

            VuuroScanHint(text: roomHintText)

            Spacer().frame(height: 8)

            VuuroCompletionPill(status: coordinator.completionStatus)

            Spacer().frame(height: 8)

            VuuroLookChecklist(check: coordinator.lookCheck, wallsDone: coordinator.completionStatus.stage != .keepScanning, room: coordinator.capturedRooms.count + 1)

            if let guess = coordinator.liveRoomTypeGuess, !coordinator.hasAnsweredRoomType {
                Spacer().frame(height: 20)
                multiGuessPill(for: guess)
            }

            Spacer(minLength: 20)

            if coordinator.capturedRooms.count >= MultiRoomCaptureCoordinator.roomCountWarningThreshold {
                Text("\(coordinator.capturedRooms.count) rooms captured. If scanning stops soon, finish this walkthrough and continue in a new one with the remaining rooms.")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
            }

            if coordinator.isApproachingSizeLimit {
                Text("This room is getting large. Walk slowly along the walls, or save here and scan the rest as a separate room.")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
            }
        }
    }

    @ViewBuilder
    private func multiGuessPill(for guess: RoomTypeClassifier.Guess) -> some View {
        VuuroCaptureGuessPill(
            typeName: RoomTypeClassifier.displayName(for: guess.type),
            onConfirm: { coordinator.confirmRoomTypeGuess() },
            onReject: {
                rejectedGuessType = guess.type
                showCorrectionDialog = true
            }
        )
        .accessibilityIdentifier("multiCapture.roomTypeGuessPill")
    }

    private var mergeSteps: [VuuroMergeStep] {
        var steps: [VuuroMergeStep] = []
        for index in coordinator.capturedRooms.indices {
            steps.append(VuuroMergeStep(label: "\(roomLabel(at: index)) aligned", isDone: true))
        }
        steps.append(VuuroMergeStep(label: "Fusing structure…", isDone: false))
        return steps
    }

    private func roomLabel(at index: Int) -> String {
        if coordinator.roomTypeConfirmations.indices.contains(index),
           let confirmation = coordinator.roomTypeConfirmations[index] {
            return confirmation.displayName
        }
        return "Room \(index + 1)"
    }

    @ViewBuilder
    private func resolutionOverlay<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            content()
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(24)
        }
    }

    private func handle(_ state: MultiRoomCaptureCoordinator.State) {
        if case .scanning = state {} else { smallRoomAccepted = false }
        switch state {
        case .scanning:
            break
        case .roomFinished(roomAvailable: true) where dropFinishedRoom:
            didRequestStopRoom = false
            dropFinishedRoom = false
            coordinator.removeCapturedRoom(at: coordinator.capturedRooms.count - 1)
            continueAfterRoomResolved()
        case .roomFinished(roomAvailable: false) where dropFinishedRoom:
            didRequestStopRoom = false
            dropFinishedRoom = false
            continueAfterRoomResolved()
        case .failed(_, _) where dropFinishedRoom:
            didRequestStopRoom = false
            dropFinishedRoom = false
            coordinator.discardPendingPartialRoom()
            continueAfterRoomResolved()
        case .roomFinished(roomAvailable: true):
            didRequestStopRoom = false
            uploadFinishedRoomEarly()
            Task { await beginPhotoStepOrContinue() }
        case .roomFinished(roomAvailable: false):
            didRequestStopRoom = false
            if pendingFinishUnit {
                continueAfterRoomResolved()
            } else {
                isDegenerateCapture = true
            }
        case .failed(let message, let partialRoomAvailable):
            didRequestStopRoom = false
            if partialRoomAvailable {
                partialRoomFailureMessage = message
            } else {
                if coordinator.hitSceneSizeLimit {
                    VuuroToast.shared.show(vuuroLocalized("This home is too big for one scan. Your rooms are kept and uploaded now. Use Continue scanning for the rest."))
                    pendingFinishUnit = true
                }
                continueAfterRoomResolved()
            }
        case .merging:
            isFinishingUnit = true
        case .unitFinished:
            guard let structure = coordinator.mergedStructure else { return }
            uploadTask = Task { await submitFused(structure) }
        case .mergeFailed(let message):
            isFinishingUnit = false
            finishWithPreUploadOrError(
                AppError(site: .captureFailed, underlying: PlainError(message: message))
            )
        case .mergeTimedOut, .mergeCancelled:
            isFinishingUnit = false
            finishWithPreUploadOrError(
                AppError(site: .captureFailed, underlying: PlainError(message: "Merging rooms didn't complete."))
            )
        }
    }

    private func finishWithPreUploadOrError(_ error: AppError) {
        if let preUploadedSession {
            self.preUploadedSession = nil
            DiagnosticsLog.shared.record(
                "Finishing with the pre-uploaded rooms after a merge problem; uploading tour photos first",
                category: .info
            )
            uploadTask = Task {
                await uploadTourPhotosThenFinish(session: preUploadedSession.session, floorPlan: preUploadedSession.floorPlan)
            }
        } else {
            onError(error, existingSession)
        }
    }

    @MainActor
    private func beginPhotoStepOrContinue() async {
        let fromMenu = photosForLastRoom
        photosForLastRoom = false
        if fromMenu {
            DiagnosticsLog.shared.record("Photos for the tour started from the Finish menu for the last room", category: .state)
        }
        guard fromMenu || PhotoTourSettings.showsStep(photosAfterRoom: photoTourAfterRoom, walkthrough: walkthroughCaptureEnabled) else {
            DiagnosticsLog.shared.record("Photos for the tour skipped after the room: off in Settings", category: .state)
            await checkRescanThenContinue()
            return
        }
        guard fromMenu || !LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState) else {
            DiagnosticsLog.shared.record("Photos for the tour skipped after the room: the phone is \(LidarHeatPlan.name(ProcessInfo.processInfo.thermalState.rawValue))", category: .state)
            VuuroToast.shared.show(vuuroLocalized("The phone is hot, so the photos for the tour are skipped for this room."))
            await checkRescanThenContinue()
            return
        }
        guard let room = coordinator.capturedRooms.last, let floor = room.floors.first else {
            if fromMenu {
                VuuroToast.shared.show(vuuroLocalized("Photos for the tour need a room with a floor outline, so the unit was finished without them."))
            }
            await checkRescanThenContinue()
            return
        }

        let roomNumber = coordinator.capturedRooms.count
        let roomKey = room.identifier.uuidString

        let worldCorners = floor.polygonCorners.map { floor.transform * simd_float4($0, 1) }
        let origin: [Double]?
        if let minX = worldCorners.map({ Double($0.x) }).min(),
           let minZ = worldCorners.map({ Double($0.z) }).min() {
            origin = [minX, minZ]
        } else {
            origin = nil
        }

        let heading = await headingProvider.currentHeadingDeg()
        let cameraYaw = RoomPhotoCaptureCoordinator.cameraYawDeg(from: coordinator.arSession)

        let photoCoordinator = RoomPhotoCaptureCoordinator(
            arSession: self.coordinator.arSession,
            room: room,
            roomNumber: roomNumber,
            roomKey: roomKey,
            captureGroupId: captureGroupId,
            structureOriginM: origin,
            initialCompassHeadingDeg: heading,
            initialCameraYawDeg: cameraYaw,
            store: .shared,
            walkthroughEnabled: walkthroughCaptureEnabled
        )
        photoCaptureContext = PhotoCaptureContext(coordinator: photoCoordinator)
    }

    @MainActor
    private func finishPhotoStepAndContinue() async {
        photoCaptureContext?.coordinator.stopWalkSampling()
        photoCaptureContext?.coordinator.recordFinishCoverage()
        photoCaptureContext = nil
        await checkRescanThenContinue()
    }

    @MainActor
    private func checkRescanThenContinue() async {
        guard let session = existingSession, let room = coordinator.capturedRooms.last else {
            continueAfterRoomResolved()
            return
        }
        if existingRoomsForRescan == nil {
            do {
                existingRoomsForRescan = try await client.fetchSession(sessionId: session.id, accessToken: session.accessToken).rooms
            } catch {
                DiagnosticsLog.shared.record("Rescan check skipped: \(error.localizedDescription)", category: .error)
                existingRoomsForRescan = []
            }
        }
        let index = coordinator.capturedRooms.count - 1
        let candidates = RescanMatcher.candidates(
            for: CapturedRoomExporter.export(room),
            floor: coordinator.floor(forRoomAt: index),
            existing: (existingRoomsForRescan ?? []).filter { $0.captureGroupId != captureGroupId },
            excluding: Set(roomReplacements.values)
        )
        guard !candidates.isEmpty else {
            continueAfterRoomResolved()
            return
        }
        rescanRoomIndex = index
        pendingRescan = PendingRescanChoice(candidates: candidates)
        persistWalkthroughProgress()
    }

    @MainActor
    private func resolveRescan(replacing roomId: String?) {
        if let stored = storedRescanResume {
            storedRescanResume = nil
            let resolved = stored.resolvingRescan(replacing: roomId)
            WalkthroughStore.save(resolved)
            DiagnosticsLog.shared.record(roomId.map { "Rescan after restart: room will replace \($0)" } ?? "Rescan after restart: added as a new room", category: .info)
            resumeFromStoredState(resolved)
            return
        }
        if let roomId, let index = rescanRoomIndex {
            roomReplacements[index] = roomId
        }
        DiagnosticsLog.shared.record(roomId.map { "Rescan: room will replace \($0)" } ?? "Rescan: added as a new room", category: .info)
        pendingRescan = nil
        rescanRoomIndex = nil
        persistWalkthroughProgress()
        continueAfterRoomResolved()
    }

    private var discardAndFinishAction: (() -> Void)? {
        guard !pendingFinishUnit, !coordinator.capturedRooms.isEmpty else { return nil }
        return {
            partialRoomFailureMessage = nil
            coordinator.discardPendingPartialRoom()
            pendingFinishUnit = true
            continueAfterRoomResolved()
        }
    }

    private func continueAfterRoomResolved() {
        if pendingFinishUnit {
            pendingFinishUnit = false
            if coordinator.capturedRooms.isEmpty {
                onError(AppError(site: .captureNoRoom, underlying: nil), existingSession)
            } else {
                uploadTask = Task { await beginFinishUnit() }
            }
        } else if pauseAfterRoom || LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState) {
            DiagnosticsLog.shared.record("Next room held: \(pauseAfterRoom ? "paused by the user" : "the phone is hot"), phone \(LidarHeatPlan.name(ProcessInfo.processInfo.thermalState.rawValue))", category: .state)
            pausedByUser = pauseAfterRoom
            pauseAfterRoom = false
            phoneHot = LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState)
            phoneCritical = LidarHeatPlan.endsRoom(ProcessInfo.processInfo.thermalState)
            waitingToCool = true
            let scan = (existingSession ?? preUploadedSession?.session ?? earlyPlan?.session).map { (sessionId: $0.id, groupId: captureGroupId) }
            Task { await coordinator.pauseCamera(keepFor: scan) }
        } else {
            startNextRoom()
        }
    }

    private func startNextRoom() {
        if walkthroughCaptureEnabled && !coordinator.capturedRooms.isEmpty {
            showDoorwayStep = true
        } else {
            coordinator.start()
        }
    }

    @MainActor
    private func beginFinishUnit() async {
        isFinishingUnit = true
        let exports = coordinator.capturedRooms.indices.map { index -> RoomPlanCaptureExport in
            var export = CapturedRoomExporter.export(
                coordinator.capturedRooms[index],
                roomTypeConfirmation: coordinator.roomTypeConfirmations[index],
                walkPath: coordinator.roomWalkPaths.indices.contains(index) ? coordinator.roomWalkPaths[index] : nil,
                headingDeg: capturedHeadingDeg
            )
            export.replacesRoomId = roomReplacements[index]
            export.entryDoorwayM = coordinator.roomEntryDoorways.indices.contains(index) ? coordinator.roomEntryDoorways[index] : nil
            export.headroomShare = coordinator.headroomShare(forRoomAt: index)
            export.headroomGrid = coordinator.headroomGrid(forRoomAt: index)
            return export
        }
        let labels = roomLabels(for: exports)
        uploadProgress.begin(roomLabels: labels)
        let floors: [String?] = coordinator.capturedRooms.indices.map { index in
            let roomFloor = coordinator.floor(forRoomAt: index)
            return roomFloor.isEmpty ? nil : roomFloor
        }
        await earlyPlanTask?.value
        earlyPlanTask = nil
        let early = earlyPlan
        earlyPlan = nil
        let finished: (session: ScanSessionResponse, floorPlan: FloorPlan)?
        if let early, early.uploadedRooms > 0 || !early.roomKeys.isEmpty {
            finished = await replaceEarlyPlan(early, exports: exports, floors: floors)
        } else {
            finished = await submitExportsSilent(exports, floors: floors, reuse: early?.session, roomKeys: early?.roomKeys ?? [:])
        }
        guard let result = finished else {
            isFinishingUnit = false
            return
        }
        preUploadedSession = result
        await coordinator.saveWorldMap(sessionId: result.session.id, groupId: captureGroupId)
        coordinator.finishUnit()
    }

    @MainActor
    private func discardEarlyPlan() {
        let task = earlyPlanTask
        task?.cancel()
        earlyPlanTask = nil
        let sentBefore = earlyPlan
        earlyPlan = nil
        guard existingSession == nil else {
            if sentBefore != nil {
                DiagnosticsLog.shared.record("Discard kept the scan this capture was added to; the rooms sent early stay until a new Finish replaces them", category: .info)
            }
            return
        }
        let storedEarly = WalkthroughStore.load()?.earlySession
        let client = client
        Task { @MainActor in
            await task?.value
            guard let session = earlyPlan?.session ?? sentBefore?.session ?? storedEarly else { return }
            earlyPlan = nil
            ScanHistoryStore.shared.remove(sessionId: session.id)
            do {
                try await client.deleteSession(sessionId: session.id, accessToken: session.accessToken)
                DiagnosticsLog.shared.record("Discard removed the scan that was created for the early floor plan", category: .info)
            } catch {
                DiagnosticsLog.shared.record("Discard could not remove the scan created for the early floor plan: \(error.localizedDescription)", category: .error)
            }
        }
    }

    @MainActor
    private func uploadFinishedRoomEarly() {
        let index = coordinator.capturedRooms.count - 1
        guard index >= 0, coordinator.roomTypeConfirmations.indices.contains(index) else { return }
        var export = CapturedRoomExporter.export(
            coordinator.capturedRooms[index],
            roomTypeConfirmation: coordinator.roomTypeConfirmations[index],
            walkPath: coordinator.roomWalkPaths.indices.contains(index) ? coordinator.roomWalkPaths[index] : nil,
            headingDeg: capturedHeadingDeg
        )
        export.entryDoorwayM = coordinator.roomEntryDoorways.indices.contains(index) ? coordinator.roomEntryDoorways[index] : nil
        export.headroomShare = coordinator.headroomShare(forRoomAt: index)
        export.headroomGrid = coordinator.headroomGrid(forRoomAt: index)
        export.captureGroupId = captureGroupId
        if let joinId = continueState.joinTargetGroupId {
            export.joinedToGroupId = joinId
        }
        guard existingSession == nil, export.hasUsableFloorOutline else { return }
        let roomFloor = coordinator.floor(forRoomAt: index).trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = earlyPlanTask
        earlyPlanTask = Task {
            await previous?.value
            await sendRoomEarly(export, roomNumber: index + 1, floor: roomFloor.isEmpty ? nil : roomFloor)
        }
    }

    @MainActor
    private func sendRoomEarly(_ export: RoomPlanCaptureExport, roomNumber: Int, floor: String?) async {
        let started = Date()
        let session: ScanSessionResponse
        if let known = existingSession ?? earlyPlan?.session {
            session = known
        } else {
            if !FloorValidation.isValid(capturedFloor) {
                capturedFloor = [identity.floor].compactMap { $0 }.map(FloorValidation.sanitized).first { !$0.isEmpty } ?? ""
            }
            do {
                session = try await client.createSession(identity: identity.withFloor(capturedFloor))
            } catch {
                DiagnosticsLog.shared.record("Floor plan not sent after room \(roomNumber), it goes up at Finish: the scan could not be created: \(error.localizedDescription)", category: .error)
                VuuroToast.shared.show(vuuroLocalized(Self.earlyPlanNotSentNotice))
                return
            }
            earlyPlan = EarlyPlanUpload(session: session, floorPlan: nil, uploadedAreas: [])
            persistWalkthroughProgress()
            ScanHistoryStore.shared.add(ScanHistoryEntry(
                sessionId: session.id,
                accessToken: session.accessToken,
                propertyId: identity.propertyId,
                unitId: identity.unitId,
                organisationId: identity.organisationId,
                purpose: identity.purpose,
                createdAt: Date(),
                expiresAt: session.expiresAt,
                occupied: identity.occupied,
                consentObtained: identity.consentObtained,
                floor: session.defaultFloor ?? identity.floor
            ))
            coordinator.lidarRecorder.link(sessionId: session.id)
        }
        let bodyJSON: Data
        let fingerprint: String?
        do {
            let encoder = client
            let location = capturedLocation
            let encoded = try await Task.detached(priority: .utility) { () throws -> (Data, String?) in
                let body = try encoder.encodeCaptureBody(capture: export, location: location, floor: floor)
                return (body, EarlyPlanUpload.fingerprint(export, location: location))
            }.value
            bodyJSON = encoded.0
            fingerprint = encoded.1
        } catch {
            DiagnosticsLog.shared.record("Floor plan not sent after room \(roomNumber), it goes up at Finish: \(error.localizedDescription)", category: .error)
            VuuroToast.shared.show(vuuroLocalized(Self.earlyPlanNotSentNotice))
            return
        }
        let roomIndex = roomNumber - 1
        let roomKey = EarlyPlanUpload.reusedKey(earlyPlan?.roomKeys ?? [:], index: roomIndex, fingerprint: fingerprint) ?? UUID().uuidString
        if let fingerprint {
            earlyPlan?.roomKeys[roomIndex] = EarlyRoomKey(key: roomKey, fingerprint: fingerprint)
            persistWalkthroughProgress()
        }
        do {
            let result = try await client.uploadCaptureKeepingRoom(
                sessionId: session.id,
                accessToken: session.accessToken,
                idempotencyKey: roomKey,
                bodyJSON: bodyJSON
            )
            earlyPlan = EarlyPlanUpload(session: session, floorPlan: result.floorPlan, uploadedAreas: (earlyPlan?.uploadedAreas ?? []) + [export.floorAreaM2], roomKeys: earlyPlan?.roomKeys ?? [:])
            if result.addedAsNew {
                VuuroToast.shared.show(vuuroLocalized(RescanResume.addedAsNewNotice))
            }
            ScanHistoryStore.shared.updateRoomSummary(
                sessionId: session.id,
                summary: RoomSummary.text(for: result.floorPlan.rooms),
                floorAreaM2: result.floorPlan.rooms.reduce(0.0) { $0 + $1.floorAreaM2 }
            )
            ScanHistoryStore.shared.updateRoomsByFloor(
                sessionId: session.id,
                roomsByFloor: CachedFloorSummary.buckets(from: result.floorPlan.rooms)
            )
            DiagnosticsLog.shared.record(
                String(format: "Floor plan sent after room %ld in %.1f s, %ld room(s) on the server", roomNumber, Date().timeIntervalSince(started), result.floorPlan.rooms.count),
                category: .info
            )
        } catch is CancellationError {
        } catch {
            if earlyPlan == nil {
                earlyPlan = EarlyPlanUpload(session: session, floorPlan: nil, uploadedAreas: [])
            }
            DiagnosticsLog.shared.record("Floor plan not sent after room \(roomNumber), it goes up at Finish: \(error.localizedDescription)", category: .error)
            VuuroToast.shared.show(vuuroLocalized(Self.earlyPlanNotSentNotice))
        }
    }

    static let stopRoomWaitSeconds = 45
    static let stopRoomBuildWaitSeconds = 120
    private static let earlyPlanNotSentNotice = "The floor plan is not sent yet. It goes up when you finish."

    @MainActor
    private func replaceEarlyPlan(
        _ early: EarlyPlanUpload,
        exports: [RoomPlanCaptureExport],
        floors: [String?]
    ) async -> (session: ScanSessionResponse, floorPlan: FloorPlan)? {
        let tagged = exports.map { export -> RoomPlanCaptureExport in
            var room = export
            room.captureGroupId = captureGroupId
            if let joinId = continueState.joinTargetGroupId {
                room.joinedToGroupId = joinId
            }
            return room
        }
        for index in tagged.indices {
            uploadProgress.markUploading(index: index)
        }
        let floorForAll: String? = {
            let trimmed = capturedFloor.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()
        do {
            let floorPlan: FloorPlan
            do {
                floorPlan = try await client.replaceRooms(
                    sessionId: early.session.id,
                    accessToken: early.session.accessToken,
                    exports: tagged,
                    location: capturedLocation,
                    floor: floorForAll,
                    floors: floors
                )
            } catch let error where !(error is CancellationError) && !EarlyPlanUpload.isNoFloorPlanYet(error) {
                DiagnosticsLog.shared.record("Finish could not replace the rooms sent early, trying once more: \(error.localizedDescription)", category: .error)
                try await Task.sleep(nanoseconds: 2_000_000_000)
                floorPlan = try await client.replaceRooms(
                    sessionId: early.session.id,
                    accessToken: early.session.accessToken,
                    exports: tagged,
                    location: capturedLocation,
                    floor: floorForAll,
                    floors: floors
                )
            }
            for index in tagged.indices {
                uploadProgress.markDone(index: index, areaM2: UploadProgressCoordinator.shownAreaM2(for: tagged[index], in: floorPlan.rooms))
            }
            ScanHistoryStore.shared.updateRoomSummary(
                sessionId: early.session.id,
                summary: RoomSummary.text(for: floorPlan.rooms),
                floorAreaM2: floorPlan.rooms.reduce(0.0) { $0 + $1.floorAreaM2 }
            )
            ScanHistoryStore.shared.updateRoomsByFloor(
                sessionId: early.session.id,
                roomsByFloor: CachedFloorSummary.buckets(from: floorPlan.rooms)
            )
            WalkthroughStore.clear()
            DiagnosticsLog.shared.record("Finish replaced the \(early.uploadedRooms) room(s) sent early with all \(tagged.count) room(s)", category: .info)
            return (early.session, floorPlan)
        } catch is CancellationError {
            onError(AppError(site: .uploadCancelled, underlying: nil), early.session)
            return nil
        } catch {
            if EarlyPlanUpload.sendsTheNormalWay(after: error, uploadedRooms: early.uploadedRooms) {
                DiagnosticsLog.shared.record("No room reached the server early (\(error.localizedDescription)), Finish saves the rooms for a later upload and sends them the normal way", category: .info)
                return await submitExportsSilent(exports, floors: floors, reuse: early.session, roomKeys: early.roomKeys)
            }
            DiagnosticsLog.shared.record("Finish could not replace the rooms sent early: \(error.localizedDescription)", category: .error)
            if EarlyPlanUpload.sameRooms(early.uploadedAreas, tagged.map(\.floorAreaM2)), roomReplacements.isEmpty, let floorPlan = early.floorPlan {
                for index in tagged.indices {
                    uploadProgress.markDone(index: index, areaM2: UploadProgressCoordinator.shownAreaM2(for: tagged[index], in: floorPlan.rooms))
                }
                WalkthroughStore.clear()
                return (early.session, floorPlan)
            }
            saveRoomsForLaterReplace(tagged, floors: floors, floorForAll: floorForAll, session: early.session)
            for index in tagged.indices {
                uploadProgress.markFailed(index: index)
            }
            onError(AppError(site: .captureUpload, underlying: error), early.session)
            return nil
        }
    }

    @MainActor
    private func saveRoomsForLaterReplace(_ exports: [RoomPlanCaptureExport], floors: [String?], floorForAll: String?, session: ScanSessionResponse) {
        var captures: [PendingUploadState.PendingCapture] = []
        for (index, export) in exports.enumerated() {
            let floor = floors.indices.contains(index) ? (floors[index] ?? "") : floorForAll
            do {
                let body = try client.encodeCaptureBody(capture: export, location: capturedLocation, floor: floor)
                captures.append(.init(idempotencyKey: UUID().uuidString, bodyJSON: body))
            } catch {
                DiagnosticsLog.shared.record("Finish could not save room \(index + 1) for a later upload: \(error.localizedDescription)", category: .error)
                return
            }
        }
        var pending = PendingUploadState(session: session, identity: identity, captures: captures, captureGroupId: captureGroupId)
        pending.replacesAllRooms = true
        PendingUploadStore.save(pending)
        WalkthroughStore.clear()
        DiagnosticsLog.shared.record("Finish saved all \(captures.count) room(s) for a later upload that replaces the rooms sent early to \(session.id)", category: .info)
    }

    @MainActor
    private func uploadTourPhotosThenFinish(session: ScanSessionResponse, floorPlan: FloorPlan) async {
        let outcome = await RoomPhotoUploader.uploadAll(
            captureGroupId: captureGroupId,
            session: session,
            floorPlan: floorPlan,
            store: .shared
        )
        showTourPhotoOutcome(outcome)
        var plan = floorPlan
        if outcome.photosUploaded > 0 {
            do {
                plan = try await client.fetchSession(sessionId: session.id, accessToken: session.accessToken)
            } catch {
                DiagnosticsLog.shared.record("Could not refresh the plan after uploading tour photos for \(session.id): \(error.localizedDescription)", category: .error)
            }
        }
        WebTourAutoPublisher.shared.publish(captureURL: coordinator.lidarRecorder.directory, planRooms: plan.rooms.count)
        onFinished(session, plan)
    }

    @MainActor
    private func showTourPhotoOutcome(_ outcome: RoomPhotoUploadOutcome) {
        if let reason = outcome.skipReason {
            VuuroToast.shared.show(reason)
        } else if outcome.photosFailed > 0 {
            VuuroToast.shared.show(
                String(format: vuuroLocalized("%lld tour photo(s) couldn't be uploaded"), outcome.photosFailed)
            )
        }
    }

    @MainActor
    private func submitFused(_ structure: CapturedStructure) async {
        guard let preUploadedSession else {
            isFinishingUnit = false
            DiagnosticsLog.shared.record(
                "submitFused called without a pre-uploaded session, surfacing error",
                category: .error
            )
            onError(
                AppError(
                    site: .captureFailed,
                    underlying: PlainError(message: "The pre-upload session was lost. Please retry from History.")
                ),
                existingSession
            )
            return
        }

        let replacementsByRoom = coordinator.replacementsForStructure(structure, replacements: roomReplacements)
        let doorwaysByRoom = coordinator.entryDoorwaysForStructure(structure)
        let headroomByRoom = coordinator.headroomSharesForStructure(structure)
        let headroomGridByRoom = coordinator.headroomGridsForStructure(structure)
        let exports = CapturedStructureExporter.export(
            structure,
            roomTypeConfirmationsByIdentifier: coordinator.roomTypeConfirmationsForStructure(structure),
            roomWalkPathsByIdentifier: coordinator.walkPathsForStructure(structure),
            headingDeg: capturedHeadingDeg
        ).enumerated().map { index, export -> RoomPlanCaptureExport in
            var tagged = export
            tagged.captureGroupId = captureGroupId
            if structure.rooms.indices.contains(index) {
                tagged.replacesRoomId = replacementsByRoom[structure.rooms[index].identifier]
                tagged.entryDoorwayM = doorwaysByRoom[structure.rooms[index].identifier]
                tagged.headroomShare = headroomByRoom[structure.rooms[index].identifier]
                tagged.headroomGrid = headroomGridByRoom[structure.rooms[index].identifier]
            }
            if let joinId = continueState.joinTargetGroupId {
                tagged.joinedToGroupId = joinId
            }
            return tagged
        }
        let floorsByRoom = coordinator.floorsForStructure(structure)
        let fusedFloors: [String?] = structure.rooms.map { room in
            let roomFloor = floorsByRoom[room.identifier] ?? capturedFloor.trimmingCharacters(in: .whitespacesAndNewlines)
            return roomFloor.isEmpty ? nil : roomFloor
        }

        guard exports.allSatisfy({ $0.hasUsableFloorOutline }) else {
            DiagnosticsLog.shared.record(
                "Fused structure had a degenerate floor outline in \(exports.filter { !$0.hasUsableFloorOutline }.count) of \(exports.count) room(s), falling back to unfused per-room tiles.",
                category: .error
            )
            isFinishingUnit = false
            self.preUploadedSession = nil
            await uploadTourPhotosThenFinish(session: preUploadedSession.session, floorPlan: preUploadedSession.floorPlan)
            return
        }

        let labels = roomLabels(for: exports)
        uploadProgress.begin(roomLabels: labels)
        isUploading = true
        isFinishingUnit = false
        defer { isUploading = false }

        for index in labels.indices {
            uploadProgress.markUploading(index: index)
        }

        do {
            let floorPlan = try await client.replaceRooms(
                sessionId: preUploadedSession.session.id,
                accessToken: preUploadedSession.session.accessToken,
                exports: exports,
                location: capturedLocation,
                floor: {
                    let trimmed = capturedFloor.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }(),
                floors: fusedFloors
            )
            for index in labels.indices {
                uploadProgress.markDone(index: index, areaM2: UploadProgressCoordinator.shownAreaM2(for: exports[index], in: floorPlan.rooms))
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            WalkthroughStore.clear()
            movePhotoOrigins(to: structure, exports: exports)
            let finishedSession = preUploadedSession.session
            self.preUploadedSession = nil
            await uploadTourPhotosThenFinish(session: finishedSession, floorPlan: floorPlan)
        } catch is CancellationError {
            self.preUploadedSession = nil
            DiagnosticsLog.shared.record(
                "Fused upload cancelled, falling back to unfused per-room tiles.",
                category: .info
            )
            await uploadTourPhotosThenFinish(session: preUploadedSession.session, floorPlan: preUploadedSession.floorPlan)
        } catch {
            DiagnosticsLog.shared.record(
                "replaceRooms failed while submitting the fused structure, falling back to unfused per-room tiles: \(error.localizedDescription)",
                category: .error
            )
            for index in labels.indices {
                uploadProgress.markFailed(index: index)
            }
            self.preUploadedSession = nil
            await uploadTourPhotosThenFinish(session: preUploadedSession.session, floorPlan: preUploadedSession.floorPlan)
        }
    }

    @MainActor
    private func movePhotoOrigins(to structure: CapturedStructure, exports: [RoomPlanCaptureExport]) {
        let mapping = coordinator.mapMergedRoomsToOriginals(structure)
        for (index, mergedRoom) in structure.rooms.enumerated() where exports.indices.contains(index) {
            guard let origin = exports[index].structureOriginM,
                  let originals = mapping[mergedRoom.identifier], originals.count == 1,
                  coordinator.capturedRooms.indices.contains(originals[0]) else { continue }
            let roomKey = coordinator.capturedRooms[originals[0]].identifier.uuidString
            do {
                guard let before = try RoomPhotoStore.shared.updateOrigin(origin, captureGroupId: captureGroupId, roomKey: roomKey) else { continue }
                let shift = before.count == 2 ? String(format: "%.2f m, %.2f m", origin[0] - before[0], origin[1] - before[1]) : "no earlier origin"
                DiagnosticsLog.shared.record("Photo360: room \(originals[0] + 1) photos follow the merged room, origin moved \(shift)", category: .info)
            } catch {
                DiagnosticsLog.shared.record("Photo360: could not move the photo origin of room \(originals[0] + 1) to the merged room: \(error.localizedDescription)", category: .error)
            }
        }
    }

    @MainActor
    private func submitExportsSilent(
        _ exports: [RoomPlanCaptureExport],
        floors: [String?]? = nil,
        reuse: ScanSessionResponse? = nil,
        roomKeys: [Int: EarlyRoomKey] = [:]
    ) async -> (session: ScanSessionResponse, floorPlan: FloorPlan)? {
        let knownSession = existingSession ?? reuse
        guard !exports.isEmpty else {
            onError(AppError(site: .captureNoRoom, underlying: nil), existingSession)
            return nil
        }
        guard exports.allSatisfy({ $0.hasUsableFloorOutline }) else {
            onError(
                AppError(
                    site: .captureFailed,
                    underlying: PlainError(message: "One or more merged rooms had a degenerate floor outline.")
                ),
                existingSession
            )
            return nil
        }

        if !FloorValidation.isValid(capturedFloor) {
            capturedFloor = [existingSession?.defaultFloor, identity.floor].compactMap { $0 }.map(FloorValidation.sanitized).first { !$0.isEmpty } ?? ""
        }
        let floorForCaptures: String? = {
            let trimmed = (capturedFloor).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()
        var captures: [PendingUploadState.PendingCapture] = []
        for (index, export) in exports.enumerated() {
            var tagged = export
            tagged.captureGroupId = captureGroupId
            if let joinId = continueState.joinTargetGroupId {
                tagged.joinedToGroupId = joinId
            }
            let roomFloor: String? = {
                guard let floors, floors.indices.contains(index) else { return floorForCaptures }
                return floors[index] ?? ""
            }()
            guard let bodyJSON = try? client.encodeCaptureBody(
                capture: tagged,
                location: capturedLocation,
                floor: roomFloor
            ) else {
                onError(
                    AppError(
                        site: .captureFailed,
                        underlying: PlainError(message: "Could not prepare a captured room for upload.")
                    ),
                    existingSession
                )
                return nil
            }
            let roomKey = EarlyPlanUpload.reusedKey(roomKeys, index: index, fingerprint: EarlyPlanUpload.fingerprint(tagged, location: capturedLocation))
            captures.append(.init(idempotencyKey: roomKey ?? UUID().uuidString, bodyJSON: bodyJSON))
        }

        var pending = PendingUploadState(session: knownSession, identity: identity, captures: captures, captureGroupId: captureGroupId)
        PendingUploadStore.save(pending)
        WalkthroughStore.clear()

        let session: ScanSessionResponse
        if let knownSession {
            session = knownSession
        } else {
            do {
                session = try await client.createSession(identity: identity.withFloor(capturedFloor))
            } catch is CancellationError {
                onError(AppError(site: .uploadCancelled, underlying: nil), existingSession)
                return nil
            } catch {
                onError(AppError(site: .sessionCreate, underlying: error), nil)
                return nil
            }
            pending.session = session
            PendingUploadStore.save(pending)
            ScanHistoryStore.shared.add(ScanHistoryEntry(
                sessionId: session.id,
                accessToken: session.accessToken,
                propertyId: identity.propertyId,
                unitId: identity.unitId,
                organisationId: identity.organisationId,
                purpose: identity.purpose,
                createdAt: Date(),
                expiresAt: session.expiresAt,
                occupied: identity.occupied,
                consentObtained: identity.consentObtained,
                floor: session.defaultFloor ?? identity.floor
            ))
        }
        coordinator.lidarRecorder.link(sessionId: session.id)

        var floorPlan: FloorPlan?
        for (index, capture) in pending.captures.enumerated() {
            uploadProgress.markUploading(index: index)
            PerfTrace.begin(.roomUpload)
            do {
                let result = try await client.uploadCaptureKeepingRoom(
                    sessionId: session.id,
                    accessToken: session.accessToken,
                    idempotencyKey: capture.idempotencyKey,
                    bodyJSON: capture.bodyJSON
                )
                floorPlan = result.floorPlan
                PerfTrace.end(.roomUpload, detail: "room \(index + 1) of \(pending.captures.count), \(capture.bodyJSON.count / 1024) KB")
                if result.addedAsNew {
                    VuuroToast.shared.show(vuuroLocalized(RescanResume.addedAsNewNotice))
                }
                uploadProgress.markDone(index: index, areaM2: exports.indices.contains(index) ? UploadProgressCoordinator.shownAreaM2(for: exports[index], in: floorPlan?.rooms) : nil)
            } catch is CancellationError {
                onError(AppError(site: .uploadCancelled, underlying: nil), session)
                return nil
            } catch {
                uploadProgress.markFailed(index: index)
                onError(AppError(site: .captureUpload, underlying: error), session)
                return nil
            }
        }
        guard let floorPlan else {
            onError(AppError(site: .captureNoRoom, underlying: nil), session)
            return nil
        }
        PendingUploadStore.clear()
        ScanHistoryStore.shared.updateRoomSummary(
            sessionId: session.id,
            summary: RoomSummary.text(for: floorPlan.rooms),
            floorAreaM2: floorPlan.rooms.reduce(0.0) { $0 + $1.floorAreaM2 }
        )
        ScanHistoryStore.shared.updateRoomsByFloor(
            sessionId: session.id,
            roomsByFloor: CachedFloorSummary.buckets(from: floorPlan.rooms)
        )
        WalkthroughStore.clear()
        return (session, floorPlan)
    }

    @MainActor
    private func submitExports(
        _ exports: [RoomPlanCaptureExport],
        floors: [String?]? = nil
    ) async -> (session: ScanSessionResponse, floorPlan: FloorPlan)? {
        isUploading = true
        defer { isUploading = false }
        return await submitExportsSilent(exports, floors: floors)
    }



    private func roomLabels(for exports: [RoomPlanCaptureExport]) -> [String] {
        exports.enumerated().map { index, export in
            if let confirmed = export.roomType?.confirmed, !confirmed.isEmpty {
                return RoomTypeClassifier.displayName(for: confirmed)
            }
            if let guess = export.roomType?.guess, !guess.isEmpty {
                return RoomTypeClassifier.displayName(for: guess)
            }
            return "Room \(index + 1)"
        }
    }
}

struct PhotoCaptureContext: Identifiable {
    let id = UUID()
    let coordinator: RoomPhotoCaptureCoordinator
}

struct PartialRoomChoiceView: View {
    let message: String
    var sizeLimitReached: Bool = false
    var onKeepAndFinish: (() -> Void)? = nil
    let onKeep: () -> Void
    let onDiscard: () -> Void
    var onDiscardAndFinish: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            Text(sizeLimitReached ? "This scan is full" : "Scan interrupted")
                .font(.headline)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if sizeLimitReached, let onKeepAndFinish {
                Text("The phone can't hold more of this home in one scan. Keep this room and finish this part, then use Continue scanning for the remaining rooms. They are added to the same scan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Keep this room and finish this part", action: onKeepAndFinish)
                    .accessibilityIdentifier("partialRoom.keepAndFinishPart")
                    .buttonStyle(.borderedProminent)
            } else {
                Text("Some of this room was captured before the interruption. You can keep it and continue, or discard it and rescan this room.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if !sizeLimitReached || onKeepAndFinish == nil {
                Button("Keep this room", action: onKeep)
                    .accessibilityIdentifier("partialRoom.keep")
                    .buttonStyle(.borderedProminent)
                Button("Discard and rescan", role: .destructive, action: onDiscard)
                    .accessibilityIdentifier("partialRoom.discard")
            }
            if let onDiscardAndFinish {
                Button("Discard and finish the unit", action: onDiscardAndFinish)
                    .accessibilityIdentifier("partialRoom.discardAndFinish")
            }
        }
        .padding()
    }
}

struct CoolDownStepView: View {
    let hot: Bool
    let critical: Bool
    let pausedByUser: Bool
    let camera: MultiRoomCaptureCoordinator.CameraPause
    let warning: PauseReturnCheck.Warning?
    let onNextRoom: () -> Void
    let onStopFinding: () -> Void
    let onFinishUnit: () -> Void

    private var busy: Bool {
        camera == .saving || camera == .finding || camera == .found
    }

    private var canLeave: Bool {
        camera != .found
    }

    private var title: String {
        switch camera {
        case .finding, .found:
            return vuuroLocalized("Finding where you were")
        case .lost:
            return vuuroLocalized("Could not find where you were")
        case .saving, .paused, .running:
            return pausedByUser && !hot ? vuuroLocalized("Paused") : vuuroLocalized("Let the phone cool down")
        }
    }

    private var message: String {
        switch camera {
        case .saving:
            return vuuroLocalized("Saving where you are, hold the phone still.")
        case .finding, .found:
            return vuuroLocalized("Point the phone slowly at the same spot you saw before the pause, until the app finds it. If it got darker, turn the lights on like before.")
        case .lost:
            return vuuroLocalized("The app could not find where you were. Go back to where you paused, turn the lights on like before, point at the same wall and try again, or finish the unit now.")
        case .paused:
            return hot
                ? vuuroLocalized("The camera is off so the phone cools faster. Remember where you are standing now. Keep the app open, locking the screen is fine. Keep the lights as they are now. It is best to wait until the phone has cooled down, but you can carry on now: point at the same wall and tap Scan next room. Your rooms so far are kept.")
                : vuuroLocalized("The camera is off. Remember where you are standing now. Keep the app open, locking the screen is fine. Keep the lights as they are now. When you are ready, come back here, point at the same wall and tap Scan next room. Your rooms so far are kept.")
        case .running where pausedByUser && !hot:
            return vuuroLocalized("The camera stays on because the app has not seen enough of this place yet to find it again. Tap Scan next room when you are ready.")
        case .running:
            return hot
                ? vuuroLocalized("The phone is hot. It is best to wait until it has cooled down, but you can scan the next room now. Your rooms so far are kept.")
                : vuuroLocalized("The phone has cooled down. You can scan the next room.")
        }
    }

    private var warningText: String? {
        guard camera == .finding || camera == .lost, let warning else { return nil }
        switch warning {
        case .darker:
            return vuuroLocalized("It is darker than when you paused. Turn the lights on like before.")
        case .brighter:
            return vuuroLocalized("The light is much brighter than when you paused. Make it like before if you can.")
        case .farAway:
            return vuuroLocalized("Still looking. You may be too far from where you paused. Walk back to that spot and point at the same wall.")
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: pausedByUser && !hot ? "pause.circle" : "thermometer.high")
                .font(.largeTitle)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let warningText {
                Label(warningText, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier("coolDown.warning")
            }
            if busy {
                ProgressView()
            }
            Button(vuuroLocalized(camera == .lost ? "Try again" : "Scan next room"), action: onNextRoom)
                .accessibilityIdentifier("coolDown.nextRoom")
                .buttonStyle(.borderedProminent)
                .disabled(busy || critical)
            if critical {
                Text(vuuroLocalized("The phone is too hot to scan now. Wait a few minutes, or finish the unit now."))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("coolDown.tooHot")
            }
            if camera == .finding {
                Button(vuuroLocalized("Stop looking"), action: onStopFinding)
                    .accessibilityIdentifier("coolDown.stopFinding")
            }
            Button("Finish the unit now", action: onFinishUnit)
                .accessibilityIdentifier("coolDown.finishUnit")
                .disabled(!canLeave)
        }
        .padding()
    }
}

struct DoorwayStepView: View {
    let onStart: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "door.left.hand.open")
                .font(.largeTitle)
            Text("Stand in the doorway")
                .font(.headline)
            Text("Walk to the doorway of the next room and hold the phone toward it. The app notes where the two rooms meet, so the walk-through can link them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("I'm in the doorway, scan next room", action: onStart)
                .accessibilityIdentifier("doorwayStep.start")
                .buttonStyle(.borderedProminent)
            Button("Skip", action: onSkip)
                .accessibilityIdentifier("doorwayStep.skip")
        }
        .padding()
    }
}

struct EarlyRoomKey: Codable, Equatable {
    let key: String
    let fingerprint: String
}

struct EarlyPlanUpload {
    let session: ScanSessionResponse
    let floorPlan: FloorPlan?
    let uploadedAreas: [Double]
    var roomKeys: [Int: EarlyRoomKey] = [:]

    var uploadedRooms: Int { uploadedAreas.count }

    static func isNoFloorPlanYet(_ error: Error) -> Bool {
        guard let serviceError = error as? ScanServiceError else { return false }
        switch serviceError {
        case .noFloorPlanYet:
            return true
        case .unexpectedStatus(let status, let body):
            return status == 409 && body.contains("no_floor_plan_yet")
        case .transport, .notConfigured:
            return false
        }
    }

    static func fingerprint(_ export: RoomPlanCaptureExport, location: CaptureLocation?) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            var data = try encoder.encode(export.withFiniteValues().export)
            data.append(try encoder.encode(location.flatMap { $0.isFinite ? $0 : nil }))
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }

    static func sendsTheNormalWay(after error: Error, uploadedRooms: Int) -> Bool {
        isNoFloorPlanYet(error) || uploadedRooms == 0
    }

    static func reusedKey(_ keys: [Int: EarlyRoomKey], index: Int, fingerprint: String?) -> String? {
        guard let fingerprint, let stored = keys[index], stored.fingerprint == fingerprint else { return nil }
        return stored.key
    }

    static func sameRooms(_ uploaded: [Double], _ finished: [Double]) -> Bool {
        uploaded.count == finished.count && zip(uploaded, finished).allSatisfy { abs($0 - $1) < 0.01 }
    }
}
