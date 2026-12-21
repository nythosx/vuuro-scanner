import SwiftUI

struct VuuroCapturePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct VuuroCaptureCircleButton: View {
    let systemName: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
                .background(Color.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(VuuroCapturePressStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}

struct VuuroScanRing: View {
    let walls: Int
    var size: CGFloat = 76
    var lineWidth: CGFloat = 5

    @State private var rotation: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(VuuroColor.lime, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(rotation))
            VStack(spacing: 1) {
                Text("\(walls)")
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(.white)
                Text("WALLS")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.6))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(walls) walls detected")
        .onAppear {
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                rotation = 360
            }
        }
    }
}

struct VuuroScanHint: View {
    let text: String
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(VuuroColor.lime)
                .frame(width: 7, height: 7)
                .shadow(color: VuuroColor.lime, radius: 10)
                .opacity(pulse ? 0.5 : 1)
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.55), in: Capsule())
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

struct VuuroCompletionPill: View {
    let status: RoomCompletionStatus
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(indicatorColor)
                .frame(width: 7, height: 7)
                .shadow(color: indicatorColor, radius: 10)
                .opacity(pulse ? 0.5 : 1)
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.55), in: Capsule())
        .accessibilityIdentifier("capture.completionPill")
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    private var indicatorColor: Color {
        switch status.stage {
        case .keepScanning: return VuuroColor.lime
        case .almostThere: return .orange
        case .ready: return VuuroColor.lime
        }
    }

    private var label: String {
        switch status.stage {
        case .keepScanning:
            return vuuroLocalized("Slowly pan around the walls")
        case .almostThere:
            guard let area = status.stableAreaM2 else {
                return vuuroLocalized("Almost there")
            }
            return String(format: vuuroLocalized("Almost there · %.1f m²"), area)
        case .ready:
            guard let area = status.stableAreaM2 else {
                return vuuroLocalized("Ready")
            }
            return String(format: vuuroLocalized("Ready · %.1f m²"), area)
        }
    }
}

struct VuuroLookChecklist: View {
    let check: LookUpDownCheck
    let wallsDone: Bool
    let room: Int

    var body: some View {
        VStack(spacing: 8) {
            if let side = check.prompt(wallsDone: wallsDone) {
                HStack(spacing: 7) {
                    Image(systemName: side == .ceiling ? "arrow.up" : "arrow.down")
                        .font(.system(size: 13, weight: .bold))
                    Text(promptText(side))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(VuuroColor.accent, in: Capsule())
                .accessibilityIdentifier("capture.lookPrompt")
                .transition(.opacity)
            }
            HStack(spacing: 8) {
                chip(vuuroLocalized("Ceiling"), done: check.ceilingDone, id: "capture.lookCeiling")
                chip(vuuroLocalized("Floor"), done: check.floorDone, id: "capture.lookFloor")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: check.prompt(wallsDone: wallsDone))
        .onChange(of: check.prompt(wallsDone: wallsDone)) { _, side in
            guard let side else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            DiagnosticsLog.shared.record("Look \(side == .ceiling ? "up" : "down") prompt shown in room \(room): \(check.logLine())", category: .state)
        }
        .onChange(of: check.ceilingDone) { _, done in
            guard done else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        .onChange(of: check.floorDone) { _, done in
            guard done else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func promptText(_ side: LookUpDownCheck.Side) -> String {
        switch side {
        case .ceiling: return vuuroLocalized("Point the phone up at the ceiling")
        case .floor: return vuuroLocalized("Point the phone down at the floor")
        }
    }

    private func chip(_ title: String, done: Bool, id: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(done ? VuuroColor.lime : .white.opacity(0.7))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.55), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
        .accessibilityValue(done ? vuuroLocalized("Done") : vuuroLocalized("Not yet"))
    }
}


struct VuuroLiveStat: View {
    let value: String
    let unit: String?
    let label: String

    var body: some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value)
                    .font(.system(size: 17, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(.white)
                if let unit {
                    Text(unit)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
            }
            Text(LocalizedStringKey(label))
                .font(.system(size: 10, weight: .bold))
                .tracking(0.5)
                .textCase(.uppercase)
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct VuuroLiveStatsRow: View {
    let stats: CaptureLiveStats

    private var heightText: String {
        guard let height = stats.heightM, height > 0 else { return "-" }
        return String(format: "%.1f", height)
    }

    private var areaText: String {
        if stats.areaM2 <= 0.01 {
            return "-"
        }
        return String(format: "%.1f", stats.areaM2)
    }

    private var areaUnit: String? {
        stats.areaM2 <= 0.01 ? nil : "m²"
    }

    private var openingsText: String {
        var text = String(format: vuuroLocalized("Doors %lld · Windows %lld"), stats.doors, stats.windows)
        if stats.openings > 0 {
            text += " · " + String(format: vuuroLocalized("Openings %lld"), stats.openings)
        }
        return text
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                VuuroLiveStat(value: "\(stats.walls)", unit: nil, label: "Walls")
                VuuroLiveStat(value: areaText, unit: areaUnit, label: "Area (est.)")
                VuuroLiveStat(value: heightText, unit: (stats.heightM ?? 0) > 0 ? "m" : nil, label: "Height")
            }
            if stats.walls > 0 {
                Text(verbatim: openingsText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .accessibilityIdentifier("capture.openingCounts")
            }
            if stats.walls >= 3 && stats.missingOpenings == .doorsAndWindows {
                Text("No doors or windows found yet. Slowly pan across door frames and windows.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(red: 1, green: 0.82, blue: 0.45))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture.noOpeningsTip")
            }
        }
    }
}

struct VuuroCaptureGuessPill: View {
    let typeName: String
    let onConfirm: () -> Void
    let onReject: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onConfirm) {
                Text("\(typeName)?")
                    .font(.system(size: 14, weight: .bold))
                    .tracking(-0.2)
                    .foregroundStyle(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
                    .padding(.leading, 16)
                    .padding(.trailing, 6)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Tap to confirm this room type")

            Button(action: onConfirm) {
                Text("✓")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Color(red: 76 / 255, green: 175 / 255, blue: 80 / 255))
                    .frame(width: 34, height: 34)
                    .background(Color(red: 76 / 255, green: 175 / 255, blue: 80 / 255).opacity(0.15), in: Circle())
            }
            .buttonStyle(VuuroCapturePressStyle())
            .accessibilityLabel("Confirm room type")

            Button(action: onReject) {
                HStack(spacing: 4) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .bold))
                    Text("Change")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255).opacity(0.08), in: Capsule())
            }
            .buttonStyle(VuuroCapturePressStyle())
            .accessibilityLabel("Change room type")
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.white.opacity(0.97), in: Capsule())
        .shadow(color: .black.opacity(0.4), radius: 32, x: 0, y: 8)
    }
}

struct VuuroCaptureTogglePill: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: isOn ? "wand.and.stars" : "wand.and.stars.inverse")
                    .font(.system(size: 11, weight: .semibold))
                Text(isOn ? "Guessing on" : "Guessing off")
                    .font(.system(size: 13, weight: .bold))
                    .tracking(-0.1)
            }
            .foregroundStyle(isOn ? Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255) : Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(isOn ? AnyShapeStyle(VuuroColor.lime) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
            .background(isOn ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Color.white.opacity(0.12)), in: Capsule())
        }
        .buttonStyle(VuuroCapturePressStyle())
    }
}

struct VuuroLiveMeshPill: View {
    let isOn: Bool
    var noMesh = false
    let action: () -> Void

    private var showsNoMesh: Bool { isOn && noMesh }

    nonisolated static func label(isOn: Bool, noMesh: Bool) -> String {
        if isOn && noMesh { return "No live mesh" }
        return isOn ? "Mesh on" : "Mesh off"
    }

    static func toast(isOn: Bool) -> String {
        isOn ? "Live mesh on: blue lines show what LiDAR has seen. Holes are places still to scan." : "Live mesh off"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: showsNoMesh ? "cube.transparent" : (isOn ? "cube.fill" : "cube"))
                    .font(.system(size: 12, weight: .semibold))
                Text(vuuroLocalized(Self.label(isOn: isOn, noMesh: noMesh)))
                    .font(.system(size: 13, weight: .bold))
                    .tracking(-0.1)
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.ultraThinMaterial, in: Capsule())
            .background(showsNoMesh ? Color.orange.opacity(0.35) : (isOn ? Color.cyan.opacity(0.35) : Color.white.opacity(0.12)), in: Capsule())
        }
        .buttonStyle(VuuroCapturePressStyle())
        .accessibilityLabel(showsNoMesh ? "No live mesh from LiDAR in this room. Hide live mesh" : (isOn ? "Hide live mesh" : "Show live mesh"))
    }
}

struct VuuroRoomsButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 15, weight: .bold))
                    .tracking(-0.2)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(VuuroCapturePressStyle())
        .accessibilityLabel("\(count) room\(count == 1 ? "" : "s") captured")
        .accessibilityHint("Review or edit the captured rooms")
    }
}

struct VuuroFinishRoomButton: View {
    let label: String
    var fixedWidth: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(LocalizedStringKey(label))
                .font(.system(size: 15, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
                .frame(maxWidth: fixedWidth ? nil : .infinity)
                .padding(.horizontal, fixedWidth ? 16 : 0)
                .padding(.vertical, 15)
                .background(VuuroColor.lime, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: VuuroColor.lime.opacity(0.4), radius: 24, x: 0, y: 8)
        }
        .buttonStyle(VuuroCapturePressStyle())
    }
}

struct VuuroFinishSecondaryButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(LocalizedStringKey(label))
                .font(.system(size: 15, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(VuuroColor.lime, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(VuuroCapturePressStyle())
    }
}

struct VuuroCaptureDiskBackground: View {
    var body: some View {
        Color.black
            .overlay(
                ZStack {
                    RadialGradient(
                        colors: [Color(red: 175 / 255, green: 223 / 255, blue: 37 / 255).opacity(0.13), .clear],
                        center: UnitPoint(x: 0.30, y: 0.25),
                        startRadius: 0,
                        endRadius: 320
                    )
                    RadialGradient(
                        colors: [Color(red: 46 / 255, green: 195 / 255, blue: 255 / 255).opacity(0.10), .clear],
                        center: UnitPoint(x: 0.72, y: 0.68),
                        startRadius: 0,
                        endRadius: 320
                    )
                    LinearGradient(
                        colors: [
                            Color(red: 26 / 255, green: 26 / 255, blue: 30 / 255),
                            Color(red: 10 / 255, green: 10 / 255, blue: 12 / 255),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            )
            .ignoresSafeArea()
    }
}