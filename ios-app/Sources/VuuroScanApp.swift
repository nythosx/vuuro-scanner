import ImageIO
import PhotosUI
import RoomPlan
import SwiftUI
import UIKit

@main
struct VuuroScanApp: App {
    @UIApplicationDelegateAdaptor(VuuroAppDelegate.self) private var appDelegate
    @AppStorage(AppLanguageSettings.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    init() {
        PerfTrace.begin(.launchToHome)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestResetOnboarding") {
            UserDefaults.standard.removeObject(forKey: OnboardingKeys.hasCompleted)
            UserDefaults.standard.removeObject(forKey: OnboardingKeys.version)
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestResetState") {
            PendingUploadStore.clear()
            WalkthroughStore.clear()
        }
        #endif
        DispatchQueue.global(qos: .utility).async {
            KeychainTokenStore.resetIfReinstalled()
            LidarCaptureLibrary.sweepStaleZips()
        }
    }

    var body: some Scene {
        WindowGroup {
            VuuroRootView()
                .tint(VuuroColor.accent)
                .environment(\.locale, AppLanguageSettings.locale(for: appLanguageRaw))
        }
    }
}

private enum OnboardingKeys {
    static let hasCompleted = "hasCompletedOnboarding"
    static let version = "onboardingCompletedVersion"
    static let currentVersion = 2
}

@MainActor
enum AppAppearance {
    static func style(dark: Bool) -> UIUserInterfaceStyle {
        dark ? .dark : .light
    }

    static func apply(dark: Bool) {
        let style = style(dark: dark)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

struct VuuroRootView: View {
    @AppStorage(OnboardingKeys.hasCompleted) private var hasCompletedOnboarding = false
    @AppStorage(OnboardingKeys.version) private var onboardingVersion = 0
    @AppStorage("darkModeEnabled") private var darkMode = false

    private var onboardingNeeded: Bool {
        !hasCompletedOnboarding || onboardingVersion < OnboardingKeys.currentVersion
    }

    var body: some View {
        Group {
            if !onboardingNeeded {
                NavigationStack {
                    ScanFlowView()
                        .background(VuuroColor.bgApp)
                }
            } else {
                OnboardingFlowView {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        hasCompletedOnboarding = true
                        onboardingVersion = OnboardingKeys.currentVersion
                    }
                }
            }
        }
        .preferredColorScheme(darkMode ? .dark : .light)
        .onAppear {
            AppAppearance.apply(dark: darkMode)
            if onboardingNeeded { PerfTrace.cancel(.launchToHome) }
        }
        .onChange(of: darkMode) { _, dark in
            AppAppearance.apply(dark: dark)
        }
        .vuuroToastHost()
        .vuuroOfflineBannerHost()
        .webTourBuildBannerHost()
    }
}

struct OnboardingFlowView: View {
    enum Stage { case onboarding, permissions }

    let onComplete: () -> Void
    @State private var stage: Stage = .onboarding

    var body: some View {
        switch stage {
        case .onboarding:
            OnboardingView(
                onSkip: {
                    DiagnosticsLog.shared.record("Onboarding skipped", category: .state)
                    onComplete()
                },
                onGetStarted: {
                    DiagnosticsLog.shared.record("Onboarding finished", category: .state)
                    stage = .permissions
                }
            )
        case .permissions:
            PermissionsView(
                onBack: { stage = .onboarding },
                onContinue: onComplete
            )
        }
    }
}

struct ScanFlowView: View {
    private enum Stage {
        case home
        case resumingUpload(PendingUploadState)
        case capturing(identity: ScanIdentity, session: ScanSessionResponse?, attempt: UUID)
        case multiRoomCapturing(identity: ScanIdentity, session: ScanSessionResponse?, attempt: UUID)
        case noteOnly(identity: ScanIdentity)
        case attachments(session: ScanSessionResponse, floorPlan: FloorPlan, identity: ScanIdentity)
        case summary(session: ScanSessionResponse, floorPlan: FloorPlan)
        case error(AppError, identity: ScanIdentity, existingSession: ScanSessionResponse?)
        case multiRoomError(AppError, identity: ScanIdentity, existingSession: ScanSessionResponse?)
    }

    @State private var stage: Stage
    @State private var showStartSheet = false
    @State private var startType: ScanStartType = .single
    @State private var showScanInstructions = false
    @State private var openSetupAfterInstructions = false
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var historyOpenEntry: ScanHistoryEntry?
    @State private var showTerms = false
    @AppStorage(AppLanguageSettings.storageKey) private var appLanguageRaw: String = AppLanguage.system.rawValue

    private var crashWatchScreen: (name: String, sessionId: String?) {
        if showHistory { return ("History", nil) }
        if showSettings { return ("Settings", nil) }
        switch stage {
        case .home: return ("Home", nil)
        case .resumingUpload: return ("Resume upload", nil)
        case .capturing(_, let session, _): return ("Room capture", session?.id)
        case .multiRoomCapturing(_, let session, _): return ("Multi-room capture", session?.id)
        case .noteOnly: return ("Note only", nil)
        case .attachments(let session, _, _): return ("Attachments", session.id)
        case .summary(let session, _): return ("Result", session.id)
        case .error(_, _, let session): return ("Error", session?.id)
        case .multiRoomError(_, _, let session): return ("Error", session?.id)
        }
    }

    init() {
        if let pending = PendingUploadStore.load(), pending.skippedAt == nil {
            _stage = State(initialValue: .resumingUpload(pending))
        } else {
            _stage = State(initialValue: .home)
        }
    }

    var body: some View {
        Group {
            switch stage {
            case .home:
                HomeView(
                    onStartSingle: {
                        beginStart(.single)
                    },
                    onStartMulti: {
                        beginStart(.multi)
                    },
                    onOpenSettings: { showSettings = true },
                    onOpenHistory: {
                        historyOpenEntry = nil
                        showHistory = true
                    },
                    onOpenScan: { entry in
                        historyOpenEntry = entry
                        showHistory = true
                    },
                    onOpenTerms: { showTerms = true },
                    onResumePendingUpload: {
                        guard let pending = PendingUploadStore.load() else {
                            DiagnosticsLog.shared.record("Unfinished upload tapped on Home, but no saved upload was found", category: .error)
                            VuuroToast.shared.show(vuuroLocalized("The unfinished upload is no longer on this phone. Check History for the scan."))
                            return
                        }
                        DiagnosticsLog.shared.record("Unfinished upload tapped on Home, resuming \(pending.captures.count) room(s)", category: .info)
                        stage = .resumingUpload(pending)
                    },
                    onResumeWalkthrough: { state in
                        guard !LidarHeatPlan.refusesNewScan() else { return }
                        stage = .multiRoomCapturing(identity: state.identity, session: state.session, attempt: UUID())
                    }
                )
                .toolbar(.hidden, for: .navigationBar)

            case .resumingUpload(let pending):
                PendingUploadRecoveryView(
                    state: pending,
                    onFinished: { session, floorPlan in
                        stage = .attachments(session: session, floorPlan: floorPlan, identity: pending.identity)
                    },
                    onDiscarded: { stage = .home },
                    onSkipped: {
                        PendingUploadStore.markSkipped()
                        stage = .home
                    }
                )
                .toolbar(.hidden, for: .navigationBar)

            case .capturing(let identity, let session, let attempt):
                RoomCaptureFlowStep(
                    identity: identity,
                    existingSession: session
                ) { session, floorPlan, addAnotherRoom in
                    if addAnotherRoom, !LidarHeatPlan.refusesNewScan() {
                        stage = .capturing(identity: identity, session: session, attempt: UUID())
                    } else {
                        stage = .attachments(session: session, floorPlan: floorPlan, identity: identity)
                    }
                } onError: { appError, sessionToResume in
                    stage = .error(appError, identity: identity, existingSession: sessionToResume)
                } onGoBack: {
                    PendingUploadStore.clear()
                    stage = .home
                } onDiscardRoom: {
                    guard !LidarHeatPlan.refusesNewScan() else { return }
                    PendingUploadStore.clear()
                    if let session {
                        stage = .capturing(identity: identity, session: session, attempt: UUID())
                    } else {
                        stage = .home
                    }
                }
                .id(attempt)
                .toolbar(.hidden, for: .navigationBar)

            case .multiRoomCapturing(let identity, let session, let attempt):
                MultiRoomCaptureFlowView(
                    identity: identity,
                    existingSession: session
                ) { session, floorPlan in
                    stage = .attachments(session: session, floorPlan: floorPlan, identity: identity)
                } onError: { appError, sessionToResume in
                    stage = .multiRoomError(appError, identity: identity, existingSession: sessionToResume)
                } onGoBack: {
                    PendingUploadStore.clear()
                    stage = .home
                }
                .id(attempt)
                .toolbar(.hidden, for: .navigationBar)

            case .noteOnly(let identity):
                NoteOnlyFlowStep(
                    identity: identity,
                    onFinished: { session, floorPlan in
                        stage = .attachments(session: session, floorPlan: floorPlan, identity: identity)
                    },
                    onGoBack: {
                        stage = .home
                    }
                )
                .toolbar(.hidden, for: .navigationBar)

            case .attachments(let session, let floorPlan, let identity):
                AttachmentsScreen(
                    session: session,
                    floorPlan: floorPlan
                ) { updated in
                    stage = .summary(session: session, floorPlan: updated)
                } onAddRoom: {
                    guard !LidarHeatPlan.refusesNewScan() else { return }
                    if ContinueRoute.addsAsUnit(rooms: floorPlan.rooms, floor: session.defaultFloor) {
                        stage = .multiRoomCapturing(identity: identity, session: session, attempt: UUID())
                    } else {
                        stage = .capturing(identity: identity, session: session, attempt: UUID())
                    }
                } onBack: {
                    PendingUploadStore.clear()
                    DraftStore.clearAll(sessionId: session.id)
                    stage = .home
                }
                .toolbar(.hidden, for: .navigationBar)

            case .summary(let session, let floorPlan):
                ResultSummaryView(session: session, floorPlan: floorPlan) {
                    DraftStore.clearAll(sessionId: session.id)
                    VuuroToast.shared.show(vuuroLocalized("Scan saved to history"))
                    stage = .home
                }
                .toolbar(.hidden, for: .navigationBar)

            case .error(let appError, let identity, let existingSession):
                ErrorView(error: appError) {
                    if let pending = PendingUploadStore.load(), pending.skippedAt == nil, pending.identity == identity {
                        stage = .resumingUpload(pending)
                    } else {
                        stage = .capturing(identity: identity, session: existingSession, attempt: UUID())
                    }
                }
                .toolbar(.hidden, for: .navigationBar)

            case .multiRoomError(let appError, let identity, let existingSession):
                ErrorView(error: appError) {
                    if let pending = PendingUploadStore.load(), pending.skippedAt == nil, pending.identity == identity {
                        stage = .resumingUpload(pending)
                    } else {
                        stage = .multiRoomCapturing(identity: identity, session: existingSession, attempt: UUID())
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .onAppear {
            CrashWatch.shared.screen(crashWatchScreen.name, sessionId: crashWatchScreen.sessionId)
        }
        .onChange(of: crashWatchScreen.name + "|" + (crashWatchScreen.sessionId ?? "")) { _, _ in
            CrashWatch.shared.screen(crashWatchScreen.name, sessionId: crashWatchScreen.sessionId)
        }
        .sheet(isPresented: $showStartSheet) {
            StartScanSheet(
                type: startType,
                onCancel: { showStartSheet = false },
                onStart: { identity in
                    showStartSheet = false
                    if startType == .multi {
                        stage = .multiRoomCapturing(identity: identity, session: nil, attempt: UUID())
                    } else {
                        stage = .capturing(identity: identity, session: nil, attempt: UUID())
                    }
                },
                onStartNoteOnly: { identity in
                    showStartSheet = false
                    stage = .noteOnly(identity: identity)
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(VuuroMetrics.sheetRadius)
        }
        .sheet(isPresented: $showScanInstructions, onDismiss: {
            if openSetupAfterInstructions {
                openSetupAfterInstructions = false
                showStartSheet = true
            }
        }) {
            ScanInstructionsView(
                type: startType,
                primaryLabel: "Got it, set up the scan",
                onPrimary: {
                    ScanInstructionsSettings.markSeen(startType)
                    openSetupAfterInstructions = true
                    showScanInstructions = false
                },
                onClose: {
                    ScanInstructionsSettings.markSeen(startType)
                    showScanInstructions = false
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(VuuroMetrics.sheetRadius)
        }
        .navigationDestination(isPresented: $showSettings) {
            SettingsView(
                onBack: { showSettings = false },
                onOpenTerms: { showTerms = true }
            )
            .toolbar(.hidden, for: .navigationBar)
        }
        .navigationDestination(isPresented: $showHistory) {
            ScanHistoryView(
                onResumeToAddRoom: { entry, continueAsUnit in
                    guard !LidarHeatPlan.refusesNewScan() else { return }
                    showHistory = false
                    if continueAsUnit {
                        stage = .multiRoomCapturing(
                            identity: entry.asResumableIdentity(),
                            session: entry.asResumableSession(),
                            attempt: UUID()
                        )
                    } else {
                        stage = .capturing(
                            identity: entry.asResumableIdentity(),
                            session: entry.asResumableSession(),
                            attempt: UUID()
                        )
                    }
                },
                onAttachToSession: { entry, floorPlan in
                    showHistory = false
                    stage = .attachments(
                        session: entry.asResumableSession(),
                        floorPlan: floorPlan,
                        identity: entry.asResumableIdentity()
                    )
                },
                onAddRoomsToHome: { identity in
                    guard !LidarHeatPlan.refusesNewScan() else { return }
                    showHistory = false
                    stage = .multiRoomCapturing(identity: identity, session: nil, attempt: UUID())
                },
                openEntry: historyOpenEntry
            )
        }
        .navigationDestination(isPresented: $showTerms) {
            TermsAndPrivacyView()
        }
    }

    private func beginStart(_ type: ScanStartType) {
        startType = type
        if ScanInstructionsSettings.hasSeen(type) {
            showStartSheet = true
        } else {
            showScanInstructions = true
        }
    }
}

private struct RoomCaptureFlowStep: View {
    let identity: ScanIdentity
    let existingSession: ScanSessionResponse?
    let onRoomCaptured: (ScanSessionResponse, FloorPlan, _ addAnotherRoom: Bool) -> Void
    let onError: (AppError, ScanSessionResponse?) -> Void
    let onGoBack: () -> Void
    let onDiscardRoom: () -> Void

    @StateObject private var coordinator = CaptureCoordinator()
    @State private var isUploading = false
    @State private var uploadTask: Task<Void, Never>?
    @State private var earlyRoomTask: Task<Void, Never>?
    @State private var earlySession: ScanSessionResponse?
    @State private var earlyRoom: EarlyRoomUpload?
    @State private var earlyRoomRequest: EarlyRoomRequest?
    @State private var didRequestStop = false
    @State private var showMissingOpeningsPrompt = false
    @State private var showGapPrompt = false
    @State private var gapMessage = ""
    @State private var gapPromptShown = false
    @State private var gapTitle = ""
    @State private var gapHasHoles = false
    @State private var missingOpenings: CaptureLiveStats.MissingOpenings = .doorsAndWindows
    @State private var partialCaptureFailureMessage: String?
    @State private var isUploadingPartialCapture = false
    @State private var showDiscardConfirmation = false
    @State private var isDegenerateCapture = false
    @State private var uploadRejection: (error: AppError, export: RoomPlanCaptureExport, session: ScanSessionResponse, idempotencyKey: String, bodyJSON: Data)?
    @State private var isRetryingUpload = false
    @State private var pendingRescan: PendingRescanChoice?
    @State private var rescanExport: RoomPlanCaptureExport?
    @State private var capturedLocation: CaptureLocation?
    @State private var capturedHeadingDeg: Double?
    @State private var photoCaptureContext: PhotoCaptureContext?
    @State private var captureGroupId: String = ""
    @State private var roomTypeGuessOn = RoomTypeGuessSettings.isEnabled
    @State private var showsLiveMesh = false
    @State private var liveMeshMissing = false
    @State private var didStart = false
    @State private var showCorrectionDialog = false
    @State private var showRoomNamePrompt = false
    @State private var rejectedGuessType: String?
    @State private var showRoomNameSheet = false
    @State private var roomNameWatch = PromptShowWatch()
    @State private var customRoomName = ""
    @State private var captureFloor: String = ""
    @State private var captureFloorBeforePrompt: String = ""
    @State private var showFloorPrompt = false
    @State private var showHowToScan = false
    @State private var cameraDenied = CameraAccess.isDenied
    @AppStorage(WalkthroughSettings.key) private var walkthroughStored = false
    private var walkthroughCaptureEnabled: Bool { WalkthroughSettings.isOn(walkthroughStored) }
    @AppStorage(PhotoTourSettings.afterRoomKey) private var photoTourAfterRoom = PhotoTourSettings.afterRoomDefault
    @AppStorage(TesterToolsSettings.key) private var testerTools = TesterToolsSettings.defaultValue
    @Environment(\.scenePhase) private var scenePhase

    private let client = ScanServiceClient()
    private let locationProvider = LocationProvider()
    private let headingProvider = HeadingProvider()

    private var debugFakeCaptureActive: Bool {
        #if DEBUG
        FakeLidarMode.isEnabled
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if !DeviceCapability.isRoomPlanSupported && !debugFakeCaptureActive {
                UnsupportedDeviceScreen(onGoBack: onGoBack)
            } else if DeviceCapability.isRoomPlanSupported && cameraDenied {
                CameraAccessDeniedScreen(onGoBack: onGoBack, onAccessRestored: { cameraDenied = false })
            } else if let photoCaptureContext {
                RoomPhotoCaptureOverlay(
                    coordinator: photoCaptureContext.coordinator,
                    onSkip: {
                        Task { await finishPhotoStepOrSubmit() }
                    },
                    onFinish: {
                        Task { await finishPhotoStepOrSubmit() }
                    }
                )
            } else if isUploadingPartialCapture {
                UploadProgressView(message: "Uploading capture…", onCancel: { uploadTask?.cancel() })
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if let partialCaptureFailureMessage {
                PartialCaptureFailureView(
                    message: partialCaptureFailureMessage,
                    onUsePartial: {
                        self.partialCaptureFailureMessage = nil
                        guard let room = coordinator.capturedRoom else {
                            onError(AppError(site: .captureNoRoom, underlying: nil), existingSession)
                            return
                        }
                        isUploadingPartialCapture = true
                        uploadTask = Task {
                            await submit(CapturedRoomExporter.export(
                                room,
                                roomTypeConfirmation: coordinator.roomTypeConfirmationForExport,
                                walkPath: coordinator.capturedRoomWalkPath,
                                headingDeg: capturedHeadingDeg
                            ))
                        }
                    },
                    onDiscard: {
                        onError(AppError(site: .captureFailed, underlying: PlainError(message: partialCaptureFailureMessage)), existingSession)
                    }
                )
            } else if isDegenerateCapture {
                DegenerateCaptureView {
                    onDiscardRoom()
                }
            } else if isRetryingUpload {
                UploadProgressView(message: "Uploading capture…", onCancel: { uploadTask?.cancel() })
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if let uploadRejection {
                UploadRejectedView(
                    error: uploadRejection.error,
                    onRetryUpload: {
                        let pending = uploadRejection
                        self.uploadRejection = nil
                        isRetryingUpload = true
                        uploadTask = Task {
                            await retryUpload(
                                session: pending.session,
                                export: pending.export,
                                idempotencyKey: pending.idempotencyKey,
                                bodyJSON: pending.bodyJSON
                            )
                        }
                    },
                    onRescan: {
                        onDiscardRoom()
                    }
                )
            } else if !DeviceCapability.isRoomPlanSupported {
                #if DEBUG
                if isUploading {
                    UploadProgressView(message: "Uploading fake capture…", onCancel: { uploadTask?.cancel() })
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    VuuroCenterView {
                        VuuroIconBadge(systemName: "wand.and.stars", tint: VuuroColor.accent, background: VuuroColor.accentSoft)
                        Text("Debug: fake capture")
                            .font(.system(size: 20, weight: .bold))
                            .tracking(-0.4)
                            .foregroundStyle(VuuroColor.textPrimary)
                        Text("This device/simulator has no LiDAR. Tap Scan to generate synthetic RoomPlan-shaped data and upload it to the configured Scan Service.")
                            .font(.system(size: 14))
                            .lineSpacing(4)
                            .foregroundStyle(VuuroColor.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                        Button("Scan (fake data)") {
                            uploadTask = Task { await submit(FakeCaptureGenerator.random()) }
                        }
                        .accessibilityIdentifier("capture.fakeScan")
                        .buttonStyle(.vuuroPrimary)
                        .padding(.top, 12)
                        .frame(maxWidth: 340)
                    }
                }
                #else
                EmptyView()
                #endif
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 0) {
                        ZStack {
                            RoomCaptureScreen(coordinator: coordinator, liveMesh: showsLiveMesh)
                                .ignoresSafeArea(edges: .top)

                            if isUploading {
                                UploadProgressView(message: "Uploading capture…", onCancel: { uploadTask?.cancel() })
                                    .padding()
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            } else if didRequestStop {
                                ProgressView("Finishing scan…")
                                    .padding()
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            } else if coordinator.state == .scanning {
                                singleCaptureOverlay
                            }
                        }
                        singleCaptureBottomChrome
                            .opacity(showsSingleCaptureChrome ? 1 : 0)
                            .allowsHitTesting(showsSingleCaptureChrome)
                    }
                }
                .onAppear {
                    guard !didStart else { return }
                    didStart = true
                    captureGroupId = UUID().uuidString
                    captureFloor = (existingSession?.defaultFloor ?? identity.floor ?? "")
                    coordinator.start()
                    Task { capturedLocation = await locationProvider.currentLocation() }
                    Task { capturedHeadingDeg = await headingProvider.currentHeadingDeg() }
                }
                .onChange(of: coordinator.state) { _, state in
                    handle(state)
                }
                .onChange(of: coordinator.cameraFeedMissing) { _, missing in
                    guard missing else { return }
                    onError(AppError(site: .captureFailed, underlying: PlainError(message: vuuroLocalized("The camera didn't start. Close any other app using the camera, then tap Try again."))), existingSession)
                }
                .task(id: didRequestStop) {
                    guard didRequestStop else { return }
                    try? await Task.sleep(nanoseconds: 45_000_000_000)
                    guard !Task.isCancelled, didRequestStop, coordinator.state == .scanning, !isUploading else { return }
                    DiagnosticsLog.shared.record("Finish room got no result from RoomPlan within 45s, surfacing an error instead of spinning", category: .error)
                    onError(AppError(site: .captureFailed, underlying: PlainError(message: vuuroLocalized("Finishing the scan took too long. Please scan the room again."))), existingSession)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background, coordinator.state == .scanning {
                        DiagnosticsLog.shared.record("App backgrounded mid-scan, ARKit/RoomPlan behavior here is unverified.", category: .state)
                    }
                }
                .captureInterruptionWarnings(isScanning: coordinator.state == .scanning)
                .onReceive(coordinator.lidarRecorder.status.$meshUnavailable) { unavailable in
                    liveMeshMissing = unavailable
                    guard unavailable, showsLiveMesh, showsSingleCaptureChrome else { return }
                    VuuroToast.shared.show(vuuroLocalized(LidarRecordingStatus.meshUnavailableText), duration: 6)
                }
                .onReceive(coordinator.lidarRecorder.status.$tooHot) { tooHot in
                    guard tooHot, showsSingleCaptureChrome else { return }
                    DiagnosticsLog.shared.record("Room finished on its own: the phone is critically hot", category: .state)
                    VuuroToast.shared.show(vuuroLocalized("The phone is too hot, so this room is finished now. Let it cool down before the next scan."), duration: 6)
                    finishSingleRoomForHeat()
                }
            }
        }
    }

    private func requestFinishSingleRoom() {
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
        nameThenFinishSingleRoom()
    }

    private func nameThenFinishSingleRoom() {
        guard coordinator.needsRoomName else {
            finishSingleRoom()
            return
        }
        DiagnosticsLog.shared.record("Room name asked: single room, guess \(coordinator.liveRoomTypeGuess?.type ?? "none")", category: .state)
        Task { @MainActor in
            await GapPromptTiming.waitForAlertToClose()
            showRoomNameSheet = true
            roomNameWatch.asked("Room name question: single room") {
                DiagnosticsLog.shared.record("Room name skipped: single room, the question did not appear", category: .state)
                finishSingleRoomAfterNaming()
            }
        }
    }

    private func finishSingleRoomAfterNaming() {
        showRoomNameSheet = false
        Task { @MainActor in
            await GapPromptTiming.waitForAlertToClose()
            finishSingleRoom()
        }
    }

    private func applySingleRoomName(_ choice: RoomNameChoice) {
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
        DiagnosticsLog.shared.record("Room named after the scan: single room, \(choice.logText)", category: .state)
    }

    private func finishSingleRoom() {
        if !FloorValidation.isValid(captureFloor) {
            captureFloorBeforePrompt = captureFloor
            showFloorPrompt = true
            return
        }
        didRequestStop = true
        coordinator.stop()
    }

    private func finishSingleRoomForHeat() {
        if !FloorValidation.isValid(captureFloor) {
            captureFloor = FloorValidation.fallback([existingSession?.defaultFloor, identity.floor])
            DiagnosticsLog.shared.record("Room finished for heat without asking the floor, floor \(captureFloor.isEmpty ? "left empty" : "taken from the scan setup")", category: .state)
        }
        didRequestStop = true
        coordinator.stop()
    }

    private var showsSingleCaptureChrome: Bool {
        coordinator.state == .scanning && !isUploading && !didRequestStop
    }

    private var singleCaptureBottomChrome: some View {
        VStack(spacing: 12) {
            VuuroLiveStatsRow(stats: coordinator.liveStats)
            VuuroFinishRoomButton(label: "Finish room") {
                DiagnosticsLog.shared.record("Finish room tapped: single room, openings \(coordinator.liveStats.missingOpenings?.logName ?? "found"), live area \(String(format: "%.1f", coordinator.liveStats.areaM2)) m² from \(coordinator.liveStats.areaSource.rawValue)", category: .state)
                if let missing = coordinator.liveStats.missingOpenings {
                    missingOpenings = missing
                    showMissingOpeningsPrompt = true
                    DiagnosticsLog.shared.record("Missing openings prompt shown: single room, \(missing.logName)", category: .state)
                } else {
                    requestFinishSingleRoom()
                }
            }
            .accessibilityIdentifier("capture.finishRoom")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    private var singleCaptureOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VuuroCaptureCircleButton(
                    systemName: "xmark",
                    accessibilityLabel: "Discard scan"
                ) {
                    DiagnosticsLog.shared.record("Discard scan asked: single room", category: .state)
                    showDiscardConfirmation = true
                }
                .accessibilityIdentifier("capture.cancel")
                Spacer(minLength: 0)
                VuuroLiveMeshPill(isOn: showsLiveMesh, noMesh: liveMeshMissing) {
                    showsLiveMesh.toggle()
                    if showsLiveMesh && coordinator.lidarRecorder.status.meshUnavailable {
                        VuuroToast.shared.show(vuuroLocalized(LidarRecordingStatus.meshUnavailableText), duration: 6)
                    } else {
                        VuuroToast.shared.show(vuuroLocalized(VuuroLiveMeshPill.toast(isOn: showsLiveMesh)))
                    }
                }
                .accessibilityIdentifier("capture.liveMesh")
                VuuroCaptureTogglePill(isOn: roomTypeGuessOn) {
                    roomTypeGuessOn.toggle()
                    RoomTypeGuessSettings.isEnabled = roomTypeGuessOn
                    DiagnosticsLog.shared.record("Room type guessing turned \(roomTypeGuessOn ? "on" : "off"): single room", category: .state)
                    VuuroToast.shared.show(vuuroLocalized(roomTypeGuessOn ? "Room-type guessing on" : "Room-type guessing off"))
                }
                .accessibilityIdentifier("capture.roomTypeGuessToggle")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            HStack {
                ScanHowToChip { showHowToScan = true }
                    .accessibilityIdentifier("capture.howToScan")
                if testerTools && TesterToolsSettings.isAvailable {
                    ScanMarkChip {
                        VuuroToast.shared.show(vuuroLocalized(coordinator.lidarRecorder.markMoment() ? "Moment marked" : "Moment not saved. Try again."))
                    }
                    .accessibilityIdentifier("capture.markMoment")
                }
                Spacer()
                Button {
                    captureFloorBeforePrompt = captureFloor
                    showFloorPrompt = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "building.2")
                            .font(.system(size: 11, weight: .semibold))
                        Text(captureFloor.isEmpty ? vuuroLocalized("Set floor") : captureFloor)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.4), in: Capsule())
                }
                .accessibilityIdentifier("capture.floor")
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
                    .accessibilityIdentifier("capture.roomPlanTip")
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

            VuuroCompletionPill(status: coordinator.completionStatus)

            Spacer().frame(height: 8)

            VuuroLookChecklist(check: coordinator.lookCheck, wallsDone: coordinator.completionStatus.stage != .keepScanning, room: 1)

            if let guess = coordinator.liveRoomTypeGuess, !coordinator.hasAnsweredRoomType {
                Spacer().frame(height: 20)
                guessPill(for: guess)
            }

            Spacer(minLength: 20)

            if coordinator.isApproachingSizeLimit {
                Text("This room is getting large. Walk slowly along the walls, or save here and scan the rest as a separate room.")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showHowToScan) {
            ScanInstructionsView(
                type: .single,
                primaryLabel: "Back to scanning",
                onPrimary: { showHowToScan = false },
                onClose: { showHowToScan = false }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(VuuroMetrics.sheetRadius)
        }
        .alert(missingOpenings.alertTitle, isPresented: $showMissingOpeningsPrompt) {
            Button("Scan more", role: .cancel) {
                DiagnosticsLog.shared.record("Missing openings prompt: kept scanning", category: .state)
            }
            .accessibilityIdentifier("capture.missingOpenings.scanMore")
            Button("Finish anyway") {
                DiagnosticsLog.shared.record("Missing openings prompt: finished anyway", category: .state)
                Task { @MainActor in
                    await GapPromptTiming.waitForAlertToClose()
                    requestFinishSingleRoom()
                }
            }
            .accessibilityIdentifier("capture.missingOpenings.finishAnyway")
        } message: {
            Text(verbatim: missingOpenings.alertMessage)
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
                .accessibilityIdentifier("capture.roomType.\(type)")
            }
            Button("Type a name…") {
                customRoomName = ""
                showRoomNamePrompt = true
            }
            .accessibilityIdentifier("capture.roomType.customName")
            Button("Other") {
                coordinator.rejectRoomTypeGuess(correctedTo: "other")
                customRoomName = ""
                showRoomNamePrompt = true
            }
            .accessibilityIdentifier("capture.roomType.other")
            Button("Not sure", role: .cancel) {
                coordinator.rejectRoomTypeGuess(correctedTo: nil)
            }
            .accessibilityIdentifier("capture.roomType.notSure")
        }
        .alert("Name this room", isPresented: $showRoomNamePrompt) {
            TextField("e.g. Study, Utility room", text: $customRoomName)
                .accessibilityIdentifier("capture.roomNameField")
                .textInputAutocapitalization(.words)
            Button("Save") {
                coordinator.nameRoom(customRoomName)
            }
            .accessibilityIdentifier("capture.roomNameSave")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The name is used for this room in the plan and the PDF.")
        }
        .sheet(isPresented: $showRoomNameSheet) {
            RoomNameSheet(
                title: vuuroLocalized("What is this room?"),
                initial: RoomNameChoice.initialSelection(confirmed: nil, guess: coordinator.liveRoomTypeGuess?.type),
                onSave: { choice in
                    applySingleRoomName(choice)
                    finishSingleRoomAfterNaming()
                },
                onSkip: {
                    DiagnosticsLog.shared.record("Room name skipped: single room", category: .state)
                    finishSingleRoomAfterNaming()
                }
            )
            .presentationDetents([.medium, .large])
            .onAppear { roomNameWatch.shown("Room name question: single room") }
        }
        .alert(gapTitle, isPresented: $showGapPrompt) {
            Button("Keep scanning", role: .cancel) {
                gapPromptShown = false
                DiagnosticsLog.shared.record("Missing parts prompt: kept scanning", category: .state)
            }
            .accessibilityIdentifier("capture.gaps.scanMore")
            if gapHasHoles, !showsLiveMesh {
                Button("Show the holes") {
                    gapPromptShown = false
                    showsLiveMesh = true
                    VuuroToast.shared.show(vuuroLocalized(VuuroLiveMeshPill.toast(isOn: true)))
                    DiagnosticsLog.shared.record("Missing parts prompt: live mesh turned on to show the holes", category: .state)
                }
                .accessibilityIdentifier("capture.gaps.showHoles")
            }
            Button("Finish anyway") {
                DiagnosticsLog.shared.record("Missing parts prompt: finished anyway", category: .state)
                nameThenFinishSingleRoom()
            }
            .accessibilityIdentifier("capture.gaps.finishAnyway")
        } message: {
            Text(verbatim: gapMessage)
        }
        .sheet(item: $pendingRescan) { choice in
            RescanChoiceSheet(
                choice: choice,
                onReplace: { roomId in resolveRescan(replacing: roomId) },
                onAddNew: { resolveRescan(replacing: nil) }
            )
        }
        .alert("Discard this scan?", isPresented: $showDiscardConfirmation) {
            Button("Discard", role: .destructive) {
                DiagnosticsLog.shared.record("Scan discarded: single room", category: .state)
                roomNameWatch.cancel()
                coordinator.stop()
                onGoBack()
            }
            .accessibilityIdentifier("capture.discardConfirm")
            Button("Keep Scanning", role: .cancel) {
                DiagnosticsLog.shared.record("Discard scan: kept scanning", category: .state)
            }
                .accessibilityIdentifier("capture.keepScanning")
        } message: {
            Text("Everything captured so far in this room will be lost.")
        }
        .alert("Which floor?", isPresented: $showFloorPrompt) {
            TextField("e.g. Attic, 1st floor", text: $captureFloor)
                .accessibilityIdentifier("capture.floorField")
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            Button("Save") {
                guard FloorValidation.isValid(captureFloor) else { return }
                Task { await persistCaptureFloor() }
            }
            .accessibilityIdentifier("capture.floorSave")
            Button("Cancel", role: .cancel) {
                captureFloor = captureFloorBeforePrompt
            }
            .accessibilityIdentifier("capture.floorCancel")
        } message: {
            Text("Applies to this room and to the next rooms you scan in this session, until you change it.")
        }
        .scanSafetyReminder()
        .portraitLocked()
    }

    @MainActor
    private func persistCaptureFloor() async {
        guard let session = existingSession else { return }
        let trimmed = captureFloor.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await client.setDefaultFloor(
                sessionId: session.id,
                accessToken: session.accessToken,
                floor: trimmed.isEmpty ? nil : trimmed
            )
            captureFloor = trimmed
            ScanHistoryStore.shared.updateFloor(sessionId: session.id, floor: trimmed.isEmpty ? nil : trimmed)
        } catch is CancellationError {
        } catch {
            DiagnosticsLog.shared.record("Failed to update default floor: \(error.localizedDescription)", category: .error)
        }
    }

    @ViewBuilder
    private func guessPill(for guess: RoomTypeClassifier.Guess) -> some View {
        VuuroCaptureGuessPill(
            typeName: RoomTypeClassifier.displayName(for: guess.type),
            onConfirm: { coordinator.confirmRoomTypeGuess() },
            onReject: {
                rejectedGuessType = guess.type
                showCorrectionDialog = true
            }
        )
        .accessibilityIdentifier("capture.roomTypeGuessPill")
    }

    private func handle(_ state: CaptureCoordinator.State) {
        switch state {
        case .finished(roomAvailable: true):
            guard let room = coordinator.capturedRoom else { return }
            startEarlyUpload(for: room)
            Task { await beginPhotoStep(for: room) }
        case .finished(roomAvailable: false):
            onError(AppError(site: .captureNoRoom, underlying: nil), existingSession)
        case .failed(let message, let partialRoomAvailable):
            if partialRoomAvailable {
                partialCaptureFailureMessage = message
            } else if didRequestStop {
                onError(AppError(site: .captureNoRoom, underlying: nil), existingSession)
            } else {
                onError(AppError(site: .captureFailed, underlying: PlainError(message: message)), existingSession)
            }
        case .scanning:
            break
        }
    }

    @MainActor
    private func beginPhotoStep(for room: CapturedRoom) async {
        guard PhotoTourSettings.showsStep(photosAfterRoom: photoTourAfterRoom, walkthrough: walkthroughCaptureEnabled) else {
            DiagnosticsLog.shared.record("Photos for the tour skipped after the room: off in Settings", category: .state)
            await finishPhotoStepOrSubmit()
            return
        }
        guard !LidarHeatPlan.isHot(ProcessInfo.processInfo.thermalState) else {
            DiagnosticsLog.shared.record("Photos for the tour skipped after the room: the phone is \(LidarHeatPlan.name(ProcessInfo.processInfo.thermalState.rawValue))", category: .state)
            VuuroToast.shared.show(vuuroLocalized("The phone is hot, so the photos for the tour are skipped for this room."))
            await finishPhotoStepOrSubmit()
            return
        }
        guard let floor = room.floors.first else {
            await finishPhotoStepOrSubmit()
            return
        }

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
            arSession: coordinator.arSession,
            room: room,
            roomNumber: 1,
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
    private func finishPhotoStepOrSubmit() async {
        photoCaptureContext?.coordinator.stopWalkSampling()
        photoCaptureContext?.coordinator.recordFinishCoverage()
        photoCaptureContext = nil
        UIApplication.shared.isIdleTimerDisabled = false
        coordinator.endARSession(reason: "the photo step is done or skipped")
        guard let room = coordinator.capturedRoom else { return }
        let export = roomExport(for: room)
        await earlyRoomTask?.value
        earlyRoomTask = nil
        if let early = earlyRoom {
            await uploadPhotosIfNeeded(session: early.session, floorPlan: early.floorPlan, export: export)
            WebTourAutoPublisher.shared.publish(captureURL: coordinator.lidarRecorder.directory, planRooms: early.floorPlan.rooms.count)
            onRoomCaptured(early.session, early.floorPlan, false)
            return
        }
        await submit(export)
    }

    private func roomExport(for room: CapturedRoom) -> RoomPlanCaptureExport {
        var export = CapturedRoomExporter.export(
            room,
            roomTypeConfirmation: coordinator.roomTypeConfirmationForExport,
            walkPath: coordinator.capturedRoomWalkPath,
            headingDeg: capturedHeadingDeg
        )
        export.headroomShare = coordinator.lidarRecorder.coverage.roomHeadroomShare
        export.headroomGrid = coordinator.lidarRecorder.coverage.roomHeadroomGrid
        if !captureGroupId.isEmpty {
            export.captureGroupId = captureGroupId
        }
        return export
    }

    @MainActor
    private func startEarlyUpload(for room: CapturedRoom) {
        guard existingSession == nil, earlyRoomTask == nil else { return }
        let export = roomExport(for: room)
        guard export.hasUsableFloorOutline else { return }
        earlyRoomTask = Task { await sendRoomEarly(export) }
    }

    @MainActor
    private func sendRoomEarly(_ export: RoomPlanCaptureExport) async {
        let started = Date()
        if !FloorValidation.isValid(captureFloor) {
            captureFloor = [identity.floor].compactMap { $0 }.map(FloorValidation.sanitized).first { !$0.isEmpty } ?? ""
        }
        let trimmedFloor = captureFloor.trimmingCharacters(in: .whitespacesAndNewlines)
        let floor: String? = trimmedFloor.isEmpty ? nil : trimmedFloor
        let bodyJSON: Data
        do {
            let encoder = client
            let location = capturedLocation
            bodyJSON = try await Task.detached(priority: .utility) {
                try encoder.encodeCaptureBody(capture: export, location: location, floor: floor)
            }.value
        } catch {
            DiagnosticsLog.shared.record("Floor plan not sent after the room, it goes up after the photos: \(error.localizedDescription)", category: .error)
            VuuroToast.shared.show(vuuroLocalized(Self.earlyPlanNotSentNotice))
            return
        }
        let session: ScanSessionResponse
        if let known = earlySession {
            session = known
        } else {
            do {
                session = try await client.createSession(identity: identity.withFloor(captureFloor))
            } catch {
                DiagnosticsLog.shared.record("Floor plan not sent after the room, it goes up after the photos: the scan could not be created: \(error.localizedDescription)", category: .error)
                VuuroToast.shared.show(vuuroLocalized(Self.earlyPlanNotSentNotice))
                return
            }
            earlySession = session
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
        let request = EarlyRoomRequest(
            key: UUID().uuidString,
            bodyJSON: bodyJSON,
            fingerprint: EarlyPlanUpload.fingerprint(export, location: capturedLocation),
            floor: floor
        )
        earlyRoomRequest = request
        do {
            let result = try await client.uploadCaptureKeepingRoom(
                sessionId: session.id,
                accessToken: session.accessToken,
                idempotencyKey: request.key,
                bodyJSON: bodyJSON
            )
            earlyRoom = EarlyRoomUpload(session: session, floorPlan: result.floorPlan)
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
                String(format: "Floor plan sent when the room finished in %.1f s, %ld room(s) on the server", Date().timeIntervalSince(started), result.floorPlan.rooms.count),
                category: .info
            )
        } catch is CancellationError {
        } catch {
            DiagnosticsLog.shared.record("Floor plan not sent after the room, it goes up after the photos: \(error.localizedDescription)", category: .error)
            VuuroToast.shared.show(vuuroLocalized(Self.earlyPlanNotSentNotice))
        }
    }

    private static let earlyPlanNotSentNotice = "The floor plan is not sent yet. It goes up when you finish."

    @MainActor
    private func rescanCandidates(for export: RoomPlanCaptureExport, session: ScanSessionResponse) async -> [RescanCandidate] {
        do {
            let plan = try await client.fetchSession(sessionId: session.id, accessToken: session.accessToken)
            return RescanMatcher.candidates(for: export, floor: captureFloor, existing: plan.rooms)
        } catch is CancellationError {
            return []
        } catch {
            DiagnosticsLog.shared.record("Rescan check skipped: \(error.localizedDescription)", category: .error)
            return []
        }
    }

    @MainActor
    private func resolveRescan(replacing roomId: String?) {
        guard var export = rescanExport else { return }
        pendingRescan = nil
        rescanExport = nil
        export.replacesRoomId = roomId
        DiagnosticsLog.shared.record(roomId.map { "Rescan: replacing \($0)" } ?? "Rescan: added as a new room", category: .info)
        uploadTask = Task { await submit(export, rescanDecided: true) }
    }

    @MainActor
    private func submit(_ export: RoomPlanCaptureExport, rescanDecided: Bool = false) async {
        var export = export
        if !captureGroupId.isEmpty {
            export.captureGroupId = captureGroupId
        }

        defer { isUploadingPartialCapture = false }
        if !FloorValidation.isValid(captureFloor) {
            captureFloor = [existingSession?.defaultFloor, identity.floor].compactMap { $0 }.map(FloorValidation.sanitized).first { !$0.isEmpty } ?? ""
        }

        guard export.hasUsableFloorOutline else {
            DiagnosticsLog.shared.record("Local reject: floor outline too small/degenerate, upload skipped", category: .error)
            isDegenerateCapture = true
            return
        }
        if !rescanDecided, let existingSession {
            isUploading = true
            let candidates = await rescanCandidates(for: export, session: existingSession)
            isUploading = false
            if !candidates.isEmpty {
                let floor = captureFloor.trimmingCharacters(in: .whitespacesAndNewlines)
                do {
                    let bodyJSON = try client.encodeCaptureBody(capture: export, location: capturedLocation, floor: floor.isEmpty ? nil : floor)
                    var pending = PendingUploadState(session: existingSession, identity: identity, captures: [.init(idempotencyKey: UUID().uuidString, bodyJSON: bodyJSON)], captureGroupId: export.captureGroupId)
                    pending.pendingRescan = StoredRescanChoice(roomIndex: 0, candidates: candidates)
                    PendingUploadStore.save(pending)
                } catch {
                    DiagnosticsLog.shared.record("The room waiting for the rescan choice was not saved, it is lost if the app closes now: \(error.localizedDescription)", category: .error)
                }
                rescanExport = export
                pendingRescan = PendingRescanChoice(candidates: candidates)
                return
            }
        }
        isUploading = true
        defer { isUploading = false }

        let trimmedFloor = captureFloor.trimmingCharacters(in: .whitespacesAndNewlines)
        let idempotencyKey: String
        let bodyJSON: Data
        if existingSession == nil, earlySession != nil, let early = earlyRoomRequest {
            idempotencyKey = early.key
            bodyJSON = early.bodyJSON
            let same = early.matches(export, location: capturedLocation, floor: trimmedFloor.isEmpty ? nil : trimmedFloor)
            DiagnosticsLog.shared.record("Finish sends the room with the same key and body as the upload after the room, so the server adds it only once\(same ? "" : "; the room changed a little since, the first version is sent")", category: .info)
        } else {
            idempotencyKey = UUID().uuidString
            do {
                bodyJSON = try client.encodeCaptureBody(
                    capture: export,
                    location: capturedLocation,
                    floor: trimmedFloor.isEmpty ? nil : trimmedFloor
                )
            } catch {
                DiagnosticsLog.shared.record("Capture could not be prepared for upload: \(error.localizedDescription)", category: .error)
                onError(AppError(site: .captureFailed, underlying: PlainError(message: "Could not prepare this capture for upload.")), existingSession)
                return
            }
        }

        let session: ScanSessionResponse
        if let existingSession {
            session = existingSession
        } else if let earlySession {
            session = earlySession
        } else {
            PendingUploadStore.save(PendingUploadState(session: nil, identity: identity, captures: [.init(idempotencyKey: idempotencyKey, bodyJSON: bodyJSON)], captureGroupId: export.captureGroupId))
            do {
                session = try await client.createSession(identity: identity.withFloor(captureFloor))
            } catch {
                onError(AppError(site: .sessionCreate, underlying: error), nil)
                return
            }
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

        PendingUploadStore.save(PendingUploadState(session: session, identity: identity, captures: [.init(idempotencyKey: idempotencyKey, bodyJSON: bodyJSON)], captureGroupId: export.captureGroupId))
        do {
            let result = try await client.uploadCaptureKeepingRoom(sessionId: session.id, accessToken: session.accessToken, idempotencyKey: idempotencyKey, bodyJSON: bodyJSON)
            let floorPlan = result.floorPlan
            if result.addedAsNew {
                VuuroToast.shared.show(vuuroLocalized(RescanResume.addedAsNewNotice))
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
            await uploadPhotosIfNeeded(session: session, floorPlan: floorPlan, export: export)
            WebTourAutoPublisher.shared.publish(captureURL: coordinator.lidarRecorder.directory, planRooms: floorPlan.rooms.count)
            onRoomCaptured(session, floorPlan, false)
        } catch {
            uploadRejection = (AppError(site: .captureUpload, underlying: error), export, session, idempotencyKey, bodyJSON)
        }
    }

    @MainActor
    private func uploadPhotosIfNeeded(session: ScanSessionResponse, floorPlan: FloorPlan, export: RoomPlanCaptureExport) async {
        guard let groupId = export.captureGroupId, !groupId.isEmpty else { return }
        let outcome = await RoomPhotoUploader.uploadAll(
            captureGroupId: groupId,
            session: session,
            floorPlan: floorPlan,
            store: .shared
        )
        if outcome.photosFailed > 0 {
            VuuroToast.shared.show(String(format: vuuroLocalized("%lld tour photo(s) couldn't be uploaded"), outcome.photosFailed))
        }
    }

    @MainActor
    private func retryUpload(session: ScanSessionResponse, export: RoomPlanCaptureExport, idempotencyKey: String, bodyJSON: Data) async {
        defer { isRetryingUpload = false }
        PendingUploadStore.save(PendingUploadState(session: session, identity: identity, captures: [.init(idempotencyKey: idempotencyKey, bodyJSON: bodyJSON)], captureGroupId: export.captureGroupId))
        do {
            let result = try await client.uploadCaptureKeepingRoom(sessionId: session.id, accessToken: session.accessToken, idempotencyKey: idempotencyKey, bodyJSON: bodyJSON)
            let floorPlan = result.floorPlan
            if result.addedAsNew {
                VuuroToast.shared.show(vuuroLocalized(RescanResume.addedAsNewNotice))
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
            await uploadPhotosIfNeeded(session: session, floorPlan: floorPlan, export: export)
            WebTourAutoPublisher.shared.publish(captureURL: coordinator.lidarRecorder.directory, planRooms: floorPlan.rooms.count)
            onRoomCaptured(session, floorPlan, false)
        } catch {
            uploadRejection = (AppError(site: .captureUpload, underlying: error), export, session, idempotencyKey, bodyJSON)
        }
    }
}

private struct NoteOnlyFlowStep: View {
    let identity: ScanIdentity
    let onFinished: (ScanSessionResponse, FloorPlan) -> Void
    let onGoBack: () -> Void

    @State private var isWorking = false
    @State private var createdSession: ScanSessionResponse?
    @State private var appError: AppError?
    private let client = ScanServiceClient()

    var body: some View {
        VuuroCenterView {
            VuuroIconBadge(
                systemName: "note.text",
                tint: VuuroColor.accent,
                background: VuuroColor.accentSoft,
                size: 72,
                iconSize: 34
            )
            Text("Notes-only session")
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(VuuroColor.textPrimary)
            Text("This phone can't capture a floor plan, but you can still save inspection notes and photos against this property.")
                .font(.system(size: 15))
                .lineSpacing(5)
                .foregroundStyle(VuuroColor.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            if isWorking {
                ProgressView()
                    .tint(VuuroColor.accent)
                    .padding(.top, 12)
            } else {
                VStack(spacing: 10) {
                    Button("Start notes-only session") {
                        Task { await createAndContinue() }
                    }
                    .accessibilityIdentifier("noteOnly.start")
                    .buttonStyle(.vuuroPrimary)

                    Button("Cancel", action: onGoBack)
                        .accessibilityIdentifier("noteOnly.cancel")
                        .buttonStyle(.vuuroGhostSmall)
                }
                .padding(.top, 12)
                .frame(maxWidth: 340)
            }

            if let appError {
                ErrorCodeView(error: appError)
                    .frame(maxWidth: 340)
                    .padding(.top, 8)
            }
        }
        .background(VuuroColor.bgApp)
    }

    @MainActor
    private func createAndContinue() async {
        guard !isWorking else { return }
        isWorking = true
        appError = nil
        defer { isWorking = false }
        do {
            let session: ScanSessionResponse
            if let createdSession {
                session = createdSession
            } else {
                session = try await client.createSession(identity: identity)
                createdSession = session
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
            let floorPlan = try await client.markNoteOnly(
                sessionId: session.id,
                accessToken: session.accessToken
            )
            onFinished(session, floorPlan)
        } catch is CancellationError {
        } catch {
            appError = AppError(site: .sessionCreate, underlying: error)
        }
    }
}

private struct EarlyRoomUpload {
    let session: ScanSessionResponse
    let floorPlan: FloorPlan
}

struct EarlyRoomRequest: Equatable {
    let key: String
    let bodyJSON: Data
    let fingerprint: String?
    let floor: String?

    func matches(_ export: RoomPlanCaptureExport, location: CaptureLocation?, floor: String?) -> Bool {
        guard let fingerprint, floor == self.floor else { return false }
        return EarlyPlanUpload.fingerprint(export, location: location) == fingerprint
    }
}
