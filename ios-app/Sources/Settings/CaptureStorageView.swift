import SwiftUI

struct CaptureStorageView: View {
    let onClose: () -> Void

    @State private var captures: [StoredCapture] = []
    @State private var loading = true
    @State private var checkingId: String?
    @State private var pending: StoredCapture?
    @State private var pendingCopy: ServerCopy = .unknown
    @State private var pendingOwnsModel = false
    @State private var showConfirm = false
    @State private var deleting = false
    @State private var notice: String?
    @State private var noticeIsError = false

    private var groups: [CaptureStorage.PropertyGroup] {
        CaptureStorage.grouped(captures)
    }

    private var totalBytes: Int64 {
        captures.reduce(0) { $0 + $1.bytes }
    }

    var body: some View {
        VStack(spacing: 0) {
            VuuroNavBar(
                title: "Stored captures",
                leading: {
                    VuuroNavButton("Done", icon: "xmark", action: onClose)
                        .accessibilityIdentifier("captureStorage.done")
                },
                trailing: { VuuroNavSpacer() }
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    summary

                    if let notice {
                        Text(notice)
                            .font(.system(size: 13))
                            .foregroundStyle(noticeIsError ? VuuroColor.danger : VuuroColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                            .accessibilityIdentifier("captureStorage.notice")
                    }

                    if loading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 24)
                    } else if captures.isEmpty {
                        Text("No captures are stored on this phone.")
                            .font(.system(size: 15))
                            .foregroundStyle(VuuroColor.textSecondary)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                            .accessibilityIdentifier("captureStorage.empty")
                    }

                    ForEach(groups) { property in
                        VuuroSectionLabel(text: "\(property.property), \(property.count) \(property.count == 1 ? "capture" : "captures"), \(CaptureStorage.sizeText(property.bytes))")
                        ForEach(property.units) { unit in
                            Text("\(unit.unit), \(CaptureStorage.sizeText(unit.bytes))")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(VuuroColor.textSecondary)
                                .padding(.horizontal, 24)
                                .padding(.top, 6)
                                .padding(.bottom, 4)
                            VuuroInputGroup {
                                ForEach(unit.captures) { capture in
                                    row(capture, last: capture.id == unit.captures.last?.id)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }

                    Spacer().frame(height: 32)
                }
            }
            .scrollIndicators(.hidden)
        }
        .background(VuuroColor.bgApp)
        .task { await reload() }
        .alert(CaptureStorage.confirmTitle(pendingCopy), isPresented: $showConfirm) {
            Button(CaptureStorage.confirmButton(pendingCopy), role: .destructive) {
                performDelete()
            }
            Button("Cancel", role: .cancel) {
                pending = nil
            }
        } message: {
            Text(CaptureStorage.confirmMessage(bytes: pending?.bytes ?? 0, copy: pendingCopy, ownsWebTourModel: pendingOwnsModel))
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(loading ? "Adding up the captures. This can take a few seconds." : "\(captures.count) \(captures.count == 1 ? "capture" : "captures"), \(CaptureStorage.sizeText(totalBytes))")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(VuuroColor.textPrimary)
                .accessibilityIdentifier("captureStorage.total")
            Text("These are the LiDAR captures kept on this phone. Deleting one frees space here. The scan, its floor plan and its photos stay.")
                .font(.system(size: 13))
                .foregroundStyle(VuuroColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private func row(_ capture: StoredCapture, last: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(capture))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(VuuroColor.textPrimary)
                    Text(subtitle(capture))
                        .font(.system(size: 13))
                        .foregroundStyle(VuuroColor.textSecondary)
                }
                Spacer(minLength: 8)
                if checkingId == capture.id {
                    ProgressView()
                } else {
                    Button {
                        ask(capture)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(VuuroColor.danger)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(deleting || checkingId != nil)
                    .accessibilityLabel("Delete capture")
                    .accessibilityIdentifier("captureStorage.delete")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            if !last {
                Divider()
            }
        }
    }

    private func title(_ capture: StoredCapture) -> String {
        capture.createdAt?.formatted(date: .abbreviated, time: .shortened) ?? capture.id
    }

    private func subtitle(_ capture: StoredCapture) -> String {
        var parts = [CaptureStorage.sizeText(capture.bytes)]
        if capture.frames > 0 {
            parts.append("\(capture.frames) photos")
        }
        if capture.sessionId == nil {
            parts.append("no scan linked")
        }
        return parts.joined(separator: ", ")
    }

    private func reload() async {
        loading = true
        let history = ScanHistoryStore.shared.entriesWithoutTokens()
        captures = await Task.detached(priority: .userInitiated) {
            CaptureStorage.load(history: history)
        }.value
        loading = false
    }

    private func ask(_ capture: StoredCapture) {
        notice = nil
        if let reason = CaptureStorage.blocker(for: capture) {
            notice = reason
            noticeIsError = true
            return
        }
        checkingId = capture.id
        let sameScan = captures.filter { $0.sessionId != nil && $0.sessionId == capture.sessionId }.count
        Task { @MainActor in
            let copy = await CaptureStorage.serverCopy(of: capture, sameScanCaptures: sameScan)
            checkingId = nil
            pending = capture
            pendingCopy = copy
            pendingOwnsModel = capture.sessionId.map { WebTourModelOwners.capture(for: $0) == capture.id } ?? false
            showConfirm = true
        }
    }

    private func performDelete() {
        guard let capture = pending else { return }
        pending = nil
        if let reason = CaptureStorage.blocker(for: capture) {
            notice = reason
            noticeIsError = true
            return
        }
        deleting = true
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try CaptureStorage.delete(capture)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            deleting = false
            switch result {
            case .success:
                notice = "\(CaptureStorage.sizeText(capture.bytes)) freed."
                noticeIsError = false
            case .failure(let error):
                notice = "Could not delete this capture: \(error.localizedDescription)"
                noticeIsError = true
                DiagnosticsLog.shared.record("Capture \(capture.id) could not be deleted: \(error.localizedDescription)", category: .error)
            }
            await reload()
        }
    }
}
