import SwiftUI

enum ScanStartType { case single, multi }

struct StartScanSheet: View {
    let type: ScanStartType
    let onCancel: () -> Void
    let onStart: (ScanIdentity) -> Void
    var onStartNoteOnly: ((ScanIdentity) -> Void)? = nil

    @State private var propertyId = ""
    @State private var unitId = ""
    @State private var organisationId = ""
    @State private var purpose: ScanPurpose = .listing
    @State private var occupied = false
    @State private var consentObtained = false
    @State private var roomTypeGuessEnabled = RoomTypeGuessSettings.isEnabled
    @State private var floor: String = ""
    @State private var isCheckingHealth = false
    @State private var healthCheckError: AppError?
    @State private var showReagreeSheet = false
    @State private var tooHotToStart = false
    @State private var pendingNoteOnlyIdentity: ScanIdentity? = nil
    @State private var previouslyUsedPropertyIds: [String] = []
    @State private var previouslyUsedUnitIds: [String] = []
    @State private var previouslyUsedOrganisationIds: [String] = []
    @State private var showHowToScan = false
    @State private var showMoreOptions = false

    private let client = ScanServiceClient()

    private var trimmedPropertyId: String { propertyId.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedUnitId: String { unitId.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedOrganisationId: String { organisationId.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var identityFieldsFilled: Bool {
        !trimmedPropertyId.isEmpty
    }

    private var canStartNoteOnly: Bool { identityFieldsFilled && (!occupied || consentObtained) }
    private var canStart: Bool { canStartNoteOnly && FloorValidation.isValid(floor) }

    private var trimmedFloor: String {
        floor.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentIdentity: ScanIdentity {
        ScanIdentity(
            propertyId: trimmedPropertyId,
            unitId: trimmedUnitId,
            organisationId: trimmedOrganisationId,
            purpose: purpose,
            occupied: occupied,
            consentObtained: occupied ? consentObtained : false,
            floor: trimmedFloor.isEmpty ? nil : trimmedFloor
        )
    }

    private func fieldHint(_ text: String) -> some View {
        Text(vuuroLocalized(text))
            .font(.system(size: 12))
            .foregroundStyle(VuuroColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 6)
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(VuuroColor.handle)
                .frame(width: 36, height: 5)
                .padding(.top, 12)
                .padding(.bottom, 16)

            HStack {
                Text(type == .multi ? "Whole unit scan" : "Single room scan")
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(VuuroColor.textPrimary)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(VuuroColor.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(VuuroColor.overlayPill.opacity(0.12), in: Circle())
                }
                .accessibilityIdentifier("startScan.cancel")
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScanHowToBanner(type: type) { showHowToScan = true }
                        .accessibilityIdentifier("startScan.howToScan")
                        .padding(.horizontal, 20)
                        .padding(.top, 4)

                    VuuroSectionLabel(text: "Property details")

                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "house", label: vuuroLocalized("Property"), showsDivider: false) {
                            TextField("e.g. Keizersgracht 12", text: $propertyId)
                                .accessibilityIdentifier("startScan.propertyId")
                                .font(.system(size: 15))
                                .tracking(-0.2)
                                .foregroundStyle(VuuroColor.textPrimary)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 20)
                    fieldHint("The building or its address. It is the name of the scan on Home and in History, and it is on the floor plan image and the PDF.")

                    if !previouslyUsedPropertyIds.isEmpty {
                        VuuroChipRow(items: previouslyUsedPropertyIds) { propertyId = $0 }
                    }

                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "building.2", label: vuuroLocalized("Unit"), showsDivider: false) {
                            TextField("e.g. 3B or Ground floor flat", text: $unitId)
                                .accessibilityIdentifier("startScan.unitId")
                                .font(.system(size: 15))
                                .tracking(-0.2)
                                .foregroundStyle(VuuroColor.textPrimary)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    fieldHint("Optional. The flat or unit in the property. It shows after the property in the same places, like Keizersgracht 12 · 3B.")

                    if !previouslyUsedUnitIds.isEmpty {
                        VuuroChipRow(items: previouslyUsedUnitIds) { unitId = $0 }
                    }

                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "briefcase", label: vuuroLocalized("Organisation"), showsDivider: false) {
                            TextField("e.g. Vuuro Rentals", text: $organisationId)
                                .accessibilityIdentifier("startScan.organisationId")
                                .font(.system(size: 15))
                                .tracking(-0.2)
                                .foregroundStyle(VuuroColor.textPrimary)
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    fieldHint("Optional. Your company or team. It is in the PDF and the admin, and History search finds it.")

                    if !previouslyUsedOrganisationIds.isEmpty {
                        VuuroChipRow(items: previouslyUsedOrganisationIds) { organisationId = $0 }
                    }

                    VuuroSectionLabel(text: "Floor")

                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "building.2", showsDivider: false) {
                            TextField("e.g. Attic, 1st floor, Basement", text: $floor)
                                .accessibilityIdentifier("startScan.floor")
                                .onChange(of: floor) { _, newValue in
                                    if newValue.unicodeScalars.count > FloorValidation.maxLength {
                                        floor = FloorValidation.sanitized(newValue)
                                    }
                                }
                                .font(.system(size: 15))
                                .tracking(-0.2)
                                .foregroundStyle(VuuroColor.textPrimary)
                                .multilineTextAlignment(.trailing)
                                .textInputAutocapitalization(.words)
                                .autocorrectionDisabled()
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 20)

                    VuuroChipRow(items: ["Attic", "1st floor", "2nd floor", "Ground", "Basement"]) { picked in
                        floor = picked
                    }

                    VuuroSectionLabel(text: "Occupancy")

                    VuuroInputGroup {
                        VuuroInputRow(
                            leadingIcon: "person.2",
                            label: "Unit is currently occupied",
                            showsDivider: occupied
                        ) {
                            Toggle("", isOn: $occupied)
                                .accessibilityIdentifier("startScan.occupied")
                                .labelsHidden()
                                .tint(VuuroColor.lime)
                                .onChange(of: occupied) { _, newValue in
                                    if !newValue { consentObtained = false }
                                }
                        }
                        if occupied {
                            VuuroInputRow(
                                leadingIcon: "signature",
                                label: "Tenant consent obtained",
                                showsDivider: false
                            ) {
                                Toggle("", isOn: $consentObtained)
                                    .accessibilityIdentifier("startScan.consent")
                                    .labelsHidden()
                                    .tint(VuuroColor.lime)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    Button {
                        showMoreOptions.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Text(vuuroLocalized("More options"))
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: showMoreOptions ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(VuuroColor.textSecondary)
                        .padding(.horizontal, 24)
                        .padding(.top, 20)
                        .padding(.bottom, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("startScan.moreOptions")

                    if showMoreOptions {
                        VuuroSectionLabel(text: "Purpose")

                        VuuroInputGroup {
                            VuuroInputRow(leadingIcon: "list.clipboard", showsDivider: false) {
                                Picker("", selection: $purpose) {
                                    ForEach(ScanPurpose.allCases) { p in
                                        Text(p.displayName).tag(p)
                                    }
                                }
                                .accessibilityIdentifier("startScan.purpose")
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .tint(VuuroColor.textPrimary)
                            }
                        }
                        .padding(.horizontal, 20)

                        VuuroSectionLabel(text: "Preferences")

                        VuuroInputGroup {
                            VuuroInputRow(
                                leadingIcon: "wand.and.stars",
                                label: "Guess room type while scanning",
                                showsDivider: false
                            ) {
                                Toggle("", isOn: $roomTypeGuessEnabled)
                                    .accessibilityIdentifier("startScan.roomTypeGuess")
                                    .labelsHidden()
                                    .tint(VuuroColor.lime)
                                    .onChange(of: roomTypeGuessEnabled) { _, newValue in
                                        RoomTypeGuessSettings.isEnabled = newValue
                                    }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    }

                    if let healthCheckError {
                        ErrorCodeView(error: healthCheckError)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                    }

                    #if DEBUG
                    VuuroSectionLabel(text: "Build")
                    Text(BuildInfo.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(VuuroColor.textSecondary)
                        .padding(.horizontal, 20)
                    #endif

                    Spacer().frame(height: 12)
                }
            }
            .scrollIndicators(.hidden)

            VStack(spacing: 0) {
                if DeviceCapability.canCaptureRooms || onStartNoteOnly == nil {
                    Button {
                        Task { await startIfHealthy() }
                    } label: {
                        if isCheckingHealth {
                            ProgressView().tint(.white)
                        } else {
                            Text(type == .multi ? "Start unit scan" : "Start room scan")
                        }
                    }
                    .accessibilityIdentifier("startScan.start")
                    .buttonStyle(.vuuroPrimary)
                    .disabled(!canStart || isCheckingHealth)
                } else if let onStartNoteOnly {
                    Text("This phone doesn't support LiDAR. You can still save inspection notes and photos, without a floor plan.")
                        .font(.system(size: 12))
                        .foregroundStyle(VuuroColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 8)
                    Button {
                        guard LegalAgreementStore.agreedVersion == LegalDocument.currentVersion else {
                            pendingNoteOnlyIdentity = currentIdentity
                            showReagreeSheet = true
                            return
                        }
                        onStartNoteOnly(currentIdentity)
                    } label: {
                        Text("Save notes and photos only")
                    }
                    .accessibilityIdentifier("startScan.noteOnly")
                    .buttonStyle(.vuuroPrimary)
                    .disabled(!canStartNoteOnly || isCheckingHealth)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .background(VuuroColor.bgApp)
            .overlay(alignment: .top) {
                Rectangle().fill(VuuroColor.borderMed).frame(height: 1)
            }
        }
        .background(VuuroColor.bgApp)
        .onAppear { loadPreviouslyUsedValues() }
        .sheet(isPresented: $showHowToScan) {
            ScanInstructionsView(
                type: type,
                primaryLabel: "Back to setup",
                onPrimary: { showHowToScan = false },
                onClose: { showHowToScan = false }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(VuuroMetrics.sheetRadius)
        }
        .alert("The phone is too hot to scan", isPresented: $tooHotToStart) {
            Button("OK", role: .cancel) {}
                .accessibilityIdentifier("startScan.tooHotOk")
        } message: {
            Text("Let it cool down for a few minutes out of the sun and off the charger, then start the scan.")
        }
        .sheet(isPresented: $showReagreeSheet) {
            NavigationStack {
                ReagreeTermsView(
                    onAgree: {
                        LegalAgreementStore.recordAgreement()
                        showReagreeSheet = false
                        if let pending = pendingNoteOnlyIdentity, let onStartNoteOnly {
                            pendingNoteOnlyIdentity = nil
                            onStartNoteOnly(pending)
                        } else {
                            pendingNoteOnlyIdentity = nil
                            Task { await startIfHealthy() }
                        }
                    },
                    onDecline: {
                        DiagnosticsLog.shared.record("Updated terms declined, the scan did not start", category: .state)
                        pendingNoteOnlyIdentity = nil
                        showReagreeSheet = false
                    }
                )
            }
        }
    }

    private func loadPreviouslyUsedValues() {
        Task { @MainActor in
            let (p, u, o, lastOrganisation) = await Task.detached(priority: .userInitiated) {
                let entries = ScanHistoryStore.shared.all()
                return (
                    Self.recentDistinctValues(\.propertyId, in: entries),
                    Self.recentDistinctValues(\.unitId, in: entries),
                    Self.recentDistinctValues(\.organisationId, in: entries),
                    Self.lastUsed(\.organisationId, in: entries)
                )
            }.value
            previouslyUsedPropertyIds = p
            previouslyUsedUnitIds = u
            previouslyUsedOrganisationIds = o
            if organisationId.isEmpty, let lastOrganisation {
                organisationId = lastOrganisation
            }
        }
    }

    nonisolated static func lastUsed(_ keyPath: KeyPath<ScanHistoryEntry, String>, in entries: [ScanHistoryEntry]) -> String? {
        entries.filter { !$0[keyPath: keyPath].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.max { $0.lastActivityAt < $1.lastActivityAt }?[keyPath: keyPath]
    }

    nonisolated private static func recentDistinctValues(
        _ keyPath: KeyPath<ScanHistoryEntry, String>,
        in entries: [ScanHistoryEntry]
    ) -> [String] {
        var seen = Set<String>()
        var values: [String] = []
        for entry in entries {
            let value = entry[keyPath: keyPath]
            if !value.isEmpty, seen.insert(value).inserted {
                values.append(value)
            }
            if values.count == 5 { break }
        }
        return values
    }

    @MainActor
    private func startIfHealthy() async {
        guard LegalAgreementStore.agreedVersion == LegalDocument.currentVersion else {
            showReagreeSheet = true
            return
        }
        guard !LidarHeatPlan.endsRoom(ProcessInfo.processInfo.thermalState) else {
            DiagnosticsLog.shared.record("Scan not started: the phone is critically hot", category: .state)
            tooHotToStart = true
            return
        }
        #if DEBUG
        if FakeLidarMode.isEnabled {
            healthCheckError = nil
            onStart(currentIdentity)
            return
        }
        #endif
        isCheckingHealth = true
        defer { isCheckingHealth = false }
        do {
            try await client.checkHealth()
            healthCheckError = nil
            onStart(currentIdentity)
        } catch {
            healthCheckError = AppError(site: .healthCheck, underlying: error)
        }
    }
}