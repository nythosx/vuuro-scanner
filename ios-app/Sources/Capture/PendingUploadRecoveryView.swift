import SwiftUI

struct PendingUploadRecoveryView: View {
    let onFinished: (ScanSessionResponse, FloorPlan) -> Void
    let onDiscarded: () -> Void
    let onSkipped: () -> Void

    @State private var currentState: PendingUploadState
    @State private var isRetrying = false
    @State private var lastError: AppError?
    @State private var retryTask: Task<Void, Never>?
    @State private var showRetryConfirmation = false
    @State private var rescanQuestion: PendingRescanChoice?

    private static let largeUnitRoomCount = 8
    private let client = ScanServiceClient()

    init(
        state: PendingUploadState,
        onFinished: @escaping (ScanSessionResponse, FloorPlan) -> Void,
        onDiscarded: @escaping () -> Void,
        onSkipped: @escaping () -> Void
    ) {
        _currentState = State(initialValue: state)
        self.onFinished = onFinished
        self.onDiscarded = onDiscarded
        self.onSkipped = onSkipped
    }

    var body: some View {
        VStack(spacing: 0) {
            VuuroNavBar(
                title: "Pending upload",
                leading: { VuuroNavSpacer() },
                trailing: { VuuroNavSpacer() }
            )

            VuuroCenterView {
                VuuroIconBadge(
                    systemName: "arrow.triangle.2.circlepath",
                    tint: VuuroColor.accent,
                    background: VuuroColor.accent.opacity(0.15)
                )

                Text("An earlier upload didn't finish")
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(VuuroColor.textPrimary)
                    .multilineTextAlignment(.center)

                Text(subtitle)
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .foregroundStyle(VuuroColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)

                if let lastError {
                    ErrorCodeView(error: lastError)
                        .frame(maxWidth: 320)
                }

                if isRetrying {
                    ProgressView()
                        .tint(VuuroColor.accent)
                        .padding(.top, 16)
                } else {
                    VStack(spacing: 10) {
                        Button("Retry upload") {
                            if let choice = currentState.pendingRescan {
                                rescanQuestion = PendingRescanChoice(candidates: choice.candidates)
                            } else {
                                showRetryConfirmation = true
                            }
                        }
                        .accessibilityIdentifier("pendingUpload.retry")
                        .buttonStyle(.vuuroPrimary)

                        Button("Skip for now", action: onSkipped)
                            .accessibilityIdentifier("pendingUpload.skip")
                            .buttonStyle(.vuuroGhostSmall)

                        Button("Discard pending") {
                            DiagnosticsLog.shared.record(
                                "Pending upload discarded by user: \(currentState.captures.count) capture(s), session \(currentState.session?.id ?? "not yet created")",
                                category: .info
                            )
                            PendingUploadStore.clear()
                            onDiscarded()
                        }
                        .accessibilityIdentifier("pendingUpload.discard")
                        .buttonStyle(.vuuroDestructiveSmall)
                    }
                    .padding(.top, 24)
                    .frame(maxWidth: 320)
                }
            }
        }
        .background(VuuroColor.bgApp)
        .alert("Retry upload?", isPresented: $showRetryConfirmation) {
            Button("Retry") {
                retryTask?.cancel()
                retryTask = Task { await retry() }
            }
            .accessibilityIdentifier("pendingUpload.retryConfirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("pendingUpload.retryCancel")
        } message: {
            Text(retryConfirmationMessage)
        }
        .sheet(item: $rescanQuestion) { choice in
            RescanChoiceSheet(
                choice: choice,
                onReplace: { roomId in resolveRescan(replacing: roomId) },
                onAddNew: { resolveRescan(replacing: nil) }
            )
        }
        .onAppear {
            DiagnosticsLog.shared.record(
                "Pending upload recovery shown: \(currentState.captures.count) capture(s), session \(currentState.session?.id ?? "not yet created")",
                category: .info
            )
        }
        .onDisappear {
            retryTask?.cancel()
        }
    }

    private var subtitle: String {
        if currentState.pendingRescan != nil {
            return "A room is saved on this device. It looks like a room you already scanned, so you'll be asked to replace it or add it before it uploads."
        }
        let count = currentState.captures.count
        let roomText = "\(count) room\(count == 1 ? "" : "s")"
        let verb = count == 1 ? "is" : "are"
        return "\(roomText) \(verb) saved on this device and ready to upload. Retry, or start fresh."
    }

    private var retryConfirmationMessage: String {
        let count = currentState.captures.count
        if count >= Self.largeUnitRoomCount {
            return "This will re-upload all \(count) rooms, which may take a while for a unit this size. Make sure you meant to tap this."
        }
        return "This will re-upload \(count) room\(count == 1 ? "" : "s") captured earlier."
    }

    @MainActor
    private func resolveRescan(replacing roomId: String?) {
        rescanQuestion = nil
        currentState = currentState.resolvingRescan(replacing: roomId)
        PendingUploadStore.save(currentState)
        DiagnosticsLog.shared.record(roomId.map { "Rescan after restart: replacing \($0)" } ?? "Rescan after restart: added as a new room", category: .info)
        retryTask?.cancel()
        retryTask = Task { await retry() }
    }

    @MainActor
    private func retry() async {
        guard !isRetrying else { return }
        isRetrying = true
        defer { isRetrying = false }
        lastError = nil

        let session: ScanSessionResponse
        if let existing = currentState.session {
            session = existing
        } else {
            do {
                session = try await client.createSession(identity: currentState.identity)
            } catch is CancellationError {
                return
            } catch {
                lastError = AppError(site: .sessionCreate, underlying: error)
                return
            }
            currentState.session = session
            PendingUploadStore.save(currentState)
            ScanHistoryStore.shared.add(ScanHistoryEntry(
                sessionId: session.id,
                accessToken: session.accessToken,
                propertyId: currentState.identity.propertyId,
                unitId: currentState.identity.unitId,
                organisationId: currentState.identity.organisationId,
                purpose: currentState.identity.purpose,
                createdAt: Date(),
                expiresAt: session.expiresAt,
                occupied: currentState.identity.occupied,
                consentObtained: currentState.identity.consentObtained,
                floor: currentState.identity.floor
            ))
        }

        guard !currentState.captures.isEmpty else {
            lastError = AppError(site: .captureNoRoom, underlying: nil)
            return
        }

        if currentState.replacesAllRooms == true {
            let floorPlan: FloorPlan
            do {
                floorPlan = try await client.replaceRooms(sessionId: session.id, accessToken: session.accessToken, bodies: currentState.captures.map(\.bodyJSON))
            } catch is CancellationError {
                return
            } catch {
                lastError = AppError(site: .captureUpload, underlying: error)
                return
            }
            PendingUploadStore.clear()
            DiagnosticsLog.shared.record("Pending upload recovered: all \(currentState.captures.count) room(s) replaced the rooms sent early in session \(session.id)", category: .info)
            if let groupId = currentState.captureGroupId, !groupId.isEmpty {
                _ = await RoomPhotoUploader.uploadAll(captureGroupId: groupId, session: session, floorPlan: floorPlan, store: .shared)
            }
            onFinished(session, floorPlan)
            return
        }

        while let capture = currentState.captures.first {
            if Task.isCancelled { return }
            let floorPlan: FloorPlan
            do {
                let result = try await client.uploadCaptureKeepingRoom(
                    sessionId: session.id,
                    accessToken: session.accessToken,
                    idempotencyKey: capture.idempotencyKey,
                    bodyJSON: capture.bodyJSON
                )
                floorPlan = result.floorPlan
                if result.addedAsNew {
                    VuuroToast.shared.show(vuuroLocalized(RescanResume.addedAsNewNotice))
                }
            } catch is CancellationError {
                return
            } catch {
                lastError = AppError(site: .captureUpload, underlying: error)
                return
            }
            currentState.captures.removeFirst()
            PendingUploadStore.save(currentState)
            if currentState.captures.isEmpty {
                PendingUploadStore.clear()
                DiagnosticsLog.shared.record(
                    "Pending upload recovered successfully into session \(session.id)",
                    category: .info
                )
                if let groupId = currentState.captureGroupId, !groupId.isEmpty {
                    _ = await RoomPhotoUploader.uploadAll(
                        captureGroupId: groupId,
                        session: session,
                        floorPlan: floorPlan,
                        store: .shared
                    )
                }
                onFinished(session, floorPlan)
                return
            }
        }
    }
}