import SwiftUI

struct SettingsView: View {
    let onBack: () -> Void
    let onOpenTerms: () -> Void

    @AppStorage("darkModeEnabled") private var darkMode: Bool = false
    @AppStorage("scanExportMeasurementUnit") private var exportUnitRaw: String = MeasurementUnit.metric.rawValue
    @AppStorage(WalkthroughSettings.key) private var walkthroughCaptureEnabled: Bool = false
    @AppStorage(PhotoTourSettings.afterRoomKey) private var photoTourAfterRoom: Bool = PhotoTourSettings.afterRoomDefault
    @AppStorage(ModelQualitySettings.key) private var modelQualityRaw: String = ModelQualitySettings.defaultMode.rawValue
    @State private var roomTypeGuess = RoomTypeGuessSettings.isEnabled
    @State private var shortExposure = ExposureCapSettings.isEnabled
    @AppStorage(HighResPhotoSettings.key) private var highResPhotos: Bool = HighResPhotoSettings.defaultValue
    @AppStorage(TesterToolsSettings.key) private var testerTools: Bool = TesterToolsSettings.defaultValue
    @AppStorage(PhotoHoleFixSettings.key) private var holeFixRaw: String = PhotoHoleFixSettings.defaultMode.rawValue
    @State private var holeFixNote: PhotoHoleFix?
    @State private var cacheSizeLabel: String = "-"
    @State private var darkModeLocal: Bool = false
    @State private var diagnosticsURL: URL?
    @State private var diagnosticsFailed = false
    @State private var showCaptureStorage = false
    @State private var showDiagnostics = false

    var body: some View {
        VStack(spacing: 0) {
            VuuroNavBar(
                title: "Settings",
                leading: {
                    VuuroNavButton("Home", icon: "chevron.left", action: onBack)
                        .accessibilityIdentifier("settings.home")
                },
                trailing: { VuuroNavSpacer() }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    identity

                    VuuroSectionLabel(text: "Appearance")
                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "moon", label: "Dark mode", showsDivider: false) {
                            Toggle("", isOn: $darkModeLocal)
                                .accessibilityIdentifier("settings.darkMode")
                                .labelsHidden()
                                .tint(VuuroColor.lime)
                                .onChange(of: darkModeLocal) { _, newValue in
                                    AppAppearance.apply(dark: newValue)
                                    darkMode = newValue
                                }
                        }
                    }
                    .padding(.horizontal, 20)

                    VuuroSectionLabel(text: "Scanning")
                    VuuroInputGroup {
                        VuuroInputRow(
                            leadingIcon: "wand.and.stars",
                            label: "Room-type guessing",
                            showsDivider: true
                        ) {
                            Toggle("", isOn: $roomTypeGuess)
                                .accessibilityIdentifier("settings.roomTypeGuess")
                                .labelsHidden()
                                .tint(VuuroColor.lime)
                                .onChange(of: roomTypeGuess) { _, newValue in
                                    RoomTypeGuessSettings.isEnabled = newValue
                                }
                        }
                        VuuroInputRow(
                            leadingIcon: "camera.aperture",
                            label: vuuroLocalized("Shorter exposure for sharper photos"),
                            showsDivider: true
                        ) {
                            Toggle("", isOn: $shortExposure)
                                .accessibilityIdentifier("settings.shortExposure")
                                .labelsHidden()
                                .tint(VuuroColor.lime)
                                .onChange(of: shortExposure) { _, newValue in
                                    ExposureCapSettings.isEnabled = newValue
                                }
                        }
                        VuuroInputRow(
                            leadingIcon: "photo",
                            label: vuuroLocalized("12 MP photos when the phone is steady"),
                            showsDivider: TesterToolsSettings.isAvailable
                        ) {
                            Toggle("", isOn: $highResPhotos)
                                .accessibilityIdentifier("settings.highResPhotos")
                                .labelsHidden()
                                .tint(VuuroColor.lime)
                        }
                        if TesterToolsSettings.isAvailable {
                            VuuroInputRow(
                                leadingIcon: "flag",
                                label: vuuroLocalized("Tester tools: Mark moment while scanning"),
                                showsDivider: false
                            ) {
                                Toggle("", isOn: $testerTools)
                                    .accessibilityIdentifier("settings.testerTools")
                                    .labelsHidden()
                                    .tint(VuuroColor.lime)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    VuuroSectionLabel(text: "Photo tour")
                    VuuroInputGroup {
                        VuuroInputRow(
                            leadingIcon: "camera",
                            label: vuuroLocalized("Photos for the tour after each room"),
                            showsDivider: false
                        ) {
                            Toggle("", isOn: $photoTourAfterRoom)
                                .accessibilityIdentifier("settings.photoTourAfterRoom")
                                .labelsHidden()
                                .tint(VuuroColor.lime)
                        }
                    }
                    .padding(.horizontal, 20)
                    Text(vuuroLocalized("On: the photo step opens after each room, so the web tour has photos. Off: Finish room goes straight on, so a LiDAR pass is not interrupted. Walk-through capture also opens it."))
                        .font(.system(size: 13))
                        .foregroundStyle(VuuroColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)

                    VuuroSectionLabel(text: "3D model")
                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "cube", showsDivider: false) {
                            Picker("3D model quality", selection: $modelQualityRaw) {
                                ForEach(ModelQualitySettings.Mode.allCases) { mode in
                                    Text(vuuroLocalized(mode.title)).tag(mode.rawValue)
                                }
                            }
                            .accessibilityIdentifier("settings.modelQuality")
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .tint(VuuroColor.textPrimary)
                        }
                    }
                    .padding(.horizontal, 20)
                    Text(vuuroLocalized(ModelQualitySettings.mode(modelQualityRaw).detail))
                        .font(.system(size: 13))
                        .foregroundStyle(VuuroColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)

                    if TesterToolsSettings.isAvailable {
                        VuuroSectionLabel(text: "Photo view, for testing")
                        VuuroInputGroup {
                            VuuroInputRow(leadingIcon: "square.dashed", showsDivider: false) {
                                Picker("Hole fix", selection: $holeFixRaw) {
                                    ForEach(PhotoHoleFix.allCases) { fix in
                                        Text(vuuroLocalized(fix.title)).tag(fix.rawValue)
                                    }
                                }
                                .accessibilityIdentifier("settings.photoHoleFix")
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .tint(VuuroColor.textPrimary)
                                .onChange(of: holeFixRaw) { _, newValue in
                                    holeFixNote = PhotoHoleFixSettings.mode(newValue)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        Text(vuuroLocalized("How the Photo view fills white patches. It applies the next time you open the Photo view."))
                            .font(.system(size: 13))
                            .foregroundStyle(VuuroColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 24)
                    }

                    if WalkthroughSettings.isAvailable {
                        VuuroSectionLabel(text: "Walk-through")
                        VuuroInputGroup {
                            VuuroInputRow(
                                leadingIcon: "figure.walk",
                                label: vuuroLocalized("Walk-through capture (beta)"),
                                showsDivider: false
                            ) {
                                Toggle("", isOn: $walkthroughCaptureEnabled)
                                    .accessibilityIdentifier("settings.walkthroughCapture")
                                    .labelsHidden()
                                    .tint(VuuroColor.lime)
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    VuuroSectionLabel(text: "Export")
                    VuuroInputGroup {
                        VuuroInputRow(leadingIcon: "ruler", showsDivider: false) {
                            Picker("Measurement unit", selection: $exportUnitRaw) {
                                ForEach(MeasurementUnit.allCases) { unit in
                                    Text(unit.displayName).tag(unit.rawValue)
                                }
                            }
                            .accessibilityIdentifier("settings.measurementUnit")
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .tint(VuuroColor.textPrimary)
                        }
                    }
                    .padding(.horizontal, 20)

                    VuuroSectionLabel(text: "Data")
                    VuuroInputGroup {
                        Button {
                            showDiagnostics = true
                        } label: {
                            VuuroInputRow(
                                leadingIcon: "list.bullet.rectangle",
                                label: "Activity log",
                                showsDivider: true
                            ) {
                                Text("View")
                                    .font(.system(size: 13))
                                    .foregroundStyle(VuuroColor.textSecondary)
                            }
                        }
                        .accessibilityIdentifier("settings.diagnostics")
                        .buttonStyle(.plain)

                        diagnosticsExportRow

                        Button {
                            showCaptureStorage = true
                        } label: {
                            VuuroInputRow(
                                leadingIcon: "externaldrive",
                                label: "Stored captures",
                                showsDivider: true
                            ) {
                                Text("Manage")
                                    .font(.system(size: 13))
                                    .foregroundStyle(VuuroColor.textSecondary)
                            }
                        }
                        .accessibilityIdentifier("settings.captureStorage")
                        .buttonStyle(.plain)

                        Button(action: clearCache) {
                            VuuroInputRow(
                                leadingIcon: "trash",
                                label: "Clear local cache",
                                showsDivider: false
                            ) {
                                Text(cacheSizeLabel)
                                    .font(.system(size: 13))
                                    .foregroundStyle(VuuroColor.textSecondary)
                            }
                        }
                        .accessibilityIdentifier("settings.clearCache")
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 20)

                    VStack(spacing: 10) {
                        Button("Terms & Privacy Policy", action: onOpenTerms)
                            .accessibilityIdentifier("settings.terms")
                            .buttonStyle(.vuuroGhostSmall)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)

                    Spacer().frame(height: 32)
                }
            }
            .scrollIndicators(.hidden)
        }
        .background(VuuroColor.bgApp)
        .alert(
            vuuroLocalized(holeFixNote?.title ?? ""),
            isPresented: Binding(get: { holeFixNote != nil }, set: { if !$0 { holeFixNote = nil } }),
            presenting: holeFixNote
        ) { _ in
            Button("OK", role: .cancel) {}
                .accessibilityIdentifier("settings.photoHoleFixOk")
        } message: { fix in
            Text(vuuroLocalized(fix.sentence))
        }
        .onAppear {
            darkModeLocal = darkMode
            computeCacheSize()
            prepareDiagnosticsExport()
        }
        .onChange(of: darkMode) { _, newValue in
            if darkModeLocal != newValue {
                darkModeLocal = newValue
            }
        }
        .modifier(SettingsChangeLog(
            walkthrough: walkthroughCaptureEnabled,
            photosAfterRoom: photoTourAfterRoom,
            modelQuality: modelQualityRaw,
            roomTypeGuess: roomTypeGuess,
            shortExposure: shortExposure,
            highResPhotos: highResPhotos,
            testerTools: testerTools,
            holeFix: holeFixRaw,
            unit: exportUnitRaw
        ))
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .sheet(isPresented: $showCaptureStorage) {
            CaptureStorageView(onClose: { showCaptureStorage = false })
        }
        .sheet(isPresented: $showDiagnostics) {
            NavigationStack {
                DiagnosticsLogView()
            }
        }
    }

    private var identity: some View {
        VStack(spacing: 8) {
            Text("V")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(
                    LinearGradient(
                        colors: [VuuroColor.accent, VuuroColor.lime],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: Circle()
                )
            Text("Vuuro Scan")
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(VuuroColor.textPrimary)
            Text("v1.0 · \(shortCommitSHA)")
                .font(.system(size: 13))
                .foregroundStyle(VuuroColor.textSecondary)
            if !BuildChannel.isStore {
                Text("Scan Service: \(BuildInfo.scanServiceBaseURL)")
                    .font(.system(size: 12))
                    .foregroundStyle(VuuroColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("settings.scanServiceURL")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private var shortCommitSHA: String {
        let sha = BuildInfo.commitSHA
        if sha.isEmpty || sha == "unknown" { return "dev" }
        return String(sha.prefix(7))
    }

    @ViewBuilder
    private var diagnosticsExportRow: some View {
        if let diagnosticsURL {
            ShareLink(item: diagnosticsURL) {
                VuuroInputRow(
                    leadingIcon: "square.and.arrow.up",
                    label: "Export diagnostics",
                    showsDivider: true
                ) {
                    Text("Share")
                        .font(.system(size: 13))
                        .foregroundStyle(VuuroColor.textSecondary)
                }
            }
            .accessibilityIdentifier("settings.exportDiagnostics")
            .buttonStyle(.plain)
        } else {
            VuuroInputRow(
                leadingIcon: "square.and.arrow.up",
                label: "Export diagnostics",
                showsDivider: true
            ) {
                Text(diagnosticsFailed ? "Unavailable" : "Preparing")
                    .font(.system(size: 13))
                    .foregroundStyle(VuuroColor.textSecondary)
            }
        }
    }

    @MainActor
    private func prepareDiagnosticsExport() {
        do {
            diagnosticsURL = try DiagnosticsReport.writeFile(
                entries: DiagnosticsLog.shared.entries,
                historyEntries: ScanHistoryStore.shared.all()
            )
            diagnosticsFailed = false
        } catch {
            diagnosticsURL = nil
            diagnosticsFailed = true
        }
    }

    private func computeCacheSize() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let contents = try? fm.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else {
            cacheSizeLabel = "0 MB"
            return
        }

        var total: Int64 = 0
        for file in contents {
            guard file.lastPathComponent.hasPrefix("floorplan-") else { continue }
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        if let exports = fm.enumerator(at: ExportNaming.rootDirectory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let file as URL in exports {
                let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                total += Int64(values?.fileSize ?? 0)
            }
        }
        cacheSizeLabel = Self.formatBytes(total)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb < 0.1 { return "0 MB" }
        if mb < 10 { return String(format: "%.1f MB", mb) }
        return String(format: "%.0f MB", mb)
    }

    private func clearCache() {
        FloorPlanImageCache.shared.clearAll()
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        if let contents = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for file in contents where file.lastPathComponent.hasPrefix("floorplan-") {
                try? fm.removeItem(at: file)
            }
        }
        try? fm.removeItem(at: ExportNaming.rootDirectory)
        computeCacheSize()
        prepareDiagnosticsExport()
        VuuroToast.shared.show(vuuroLocalized("Cache cleared"))
    }
}

private struct SettingsChangeLog: ViewModifier {
    let walkthrough: Bool
    let photosAfterRoom: Bool
    let modelQuality: String
    let roomTypeGuess: Bool
    let shortExposure: Bool
    let highResPhotos: Bool
    let testerTools: Bool
    let holeFix: String
    let unit: String

    func body(content: Content) -> some View {
        content
            .onChange(of: walkthrough) { _, value in record("Walk-through capture", value) }
            .onChange(of: photosAfterRoom) { _, value in record("Photos for the tour after each room", value) }
            .onChange(of: modelQuality) { _, value in record("3D model quality", value) }
            .onChange(of: roomTypeGuess) { _, value in record("Room type guessing", value) }
            .onChange(of: shortExposure) { _, value in record("Short exposure", value) }
            .onChange(of: highResPhotos) { _, value in record("High resolution photos", value) }
            .onChange(of: testerTools) { _, value in record("Tester tools", value) }
            .onChange(of: holeFix) { _, value in record("Photo hole fix", value) }
            .onChange(of: unit) { _, value in record("Measurement unit", value) }
    }

    private func record(_ name: String, _ value: Bool) {
        record(name, value ? "on" : "off")
    }

    private func record(_ name: String, _ value: String) {
        DiagnosticsLog.shared.record("Settings: \(name) set to \(value)", category: .state)
    }
}
