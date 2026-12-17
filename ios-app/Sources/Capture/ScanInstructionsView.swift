import SwiftUI

enum ScanInstructionsSettings {
    private static func key(_ type: ScanStartType) -> String {
        switch type {
        case .single: return "scanInstructions.seen.single"
        case .multi: return "scanInstructions.seen.multi"
        }
    }

    static func hasSeen(_ type: ScanStartType) -> Bool {
        UserDefaults.standard.bool(forKey: key(type))
    }

    static func markSeen(_ type: ScanStartType) {
        UserDefaults.standard.set(true, forKey: key(type))
    }
}

private struct ScanInstructionItem {
    let icon: String
    let title: String
    let detail: String
}

struct ScanInstructionsView: View {
    let type: ScanStartType
    let primaryLabel: String
    let onPrimary: () -> Void
    let onClose: () -> Void

    private var sheetTitle: String {
        type == .multi ? "Whole unit scan" : "Single room scan"
    }

    private var heroTitle: String {
        type == .multi ? "Walk once, capture everything." : "One room at a time."
    }

    private var heroSubtitle: String {
        type == .multi
            ? "Scan room after room in one walk. At the end, all rooms become one plan."
            : "Each room is scanned on its own. It shows as its own tile on the plan."
    }

    private var steps: [ScanInstructionItem] {
        switch type {
        case .single:
            return [
                ScanInstructionItem(icon: "", title: "Fill in the property details", detail: "Then tap Start room scan. Scanning starts right away."),
                ScanInstructionItem(icon: "", title: "Walk along the walls, not the middle", detail: "Hold the phone upright at chest height. Keep each wall in view for a few seconds. The ring counts the walls found."),
                ScanInstructionItem(icon: "", title: "Cover every corner and doorway", detail: "The plan follows the floor outline. Make sure it closes all the way around."),
                ScanInstructionItem(icon: "", title: "Point up and down in every corner", detail: "Sweep from the floor to the ceiling along each wall, and look at the line where the wall meets the ceiling. Then point the phone straight up at the ceiling and straight down at the floor until Ceiling and Floor under the scan status get a check. Tops of walls, ceilings and floors are the parts most often missed."),
                ScanInstructionItem(icon: "", title: "Fill the gaps on the map", detail: "Before you finish, check the coverage map. Go back to anything still marked Missing and look at it from another side. Tap Mesh at the top to see the holes on the camera: the floor and the tops of the walls need to be covered too."),
                ScanInstructionItem(icon: "", title: "Tap Finish room", detail: "The room uploads and the notes and photos screen opens. Scan another room is there too."),
            ]
        case .multi:
            return [
                ScanInstructionItem(icon: "", title: "Start in the first room", detail: "Fill in the property details. Then tap Start unit scan. Scanning starts right away."),
                ScanInstructionItem(icon: "", title: "Scan the room slowly", detail: "Walk along the walls and pan around all the corners before you leave the room."),
                ScanInstructionItem(icon: "", title: "Point up and down in every corner", detail: "Sweep from the floor to the ceiling along each wall, and look at the line where the wall meets the ceiling. Then point the phone straight up at the ceiling and straight down at the floor until Ceiling and Floor under the scan status get a check. Tops of walls, ceilings and floors are the parts most often missed."),
                ScanInstructionItem(icon: "", title: "Fill the gaps on the map", detail: "Before Save & next, check the coverage map. Go back to anything still marked Missing and look at it from another side. Tap Mesh at the top to see the holes on the camera: the floor and the tops of the walls need to be covered too."),
                ScanInstructionItem(icon: "", title: "Tap Save & next", detail: "The room is saved on this phone. The next room starts scanning. Keep the camera up as you walk."),
                ScanInstructionItem(icon: "", title: "Repeat for every room", detail: "Tap the room counter next to Save & next. There you can see, rescan or delete saved rooms."),
                ScanInstructionItem(icon: "", title: "Tap Finish in the last room", detail: "Finish shows once the first room is saved. The room you are scanning is included. Then all rooms are merged and uploaded."),
            ]
        }
    }

    private var tips: [ScanInstructionItem] {
        let shared = [
            ScanInstructionItem(icon: "eye", title: "Stay aware of your surroundings", detail: "You look at the phone while you walk. Every few steps, look up at the room. Watch for cables, steps, door sills, toys, pets and people. Do not walk backwards. Scan stairs, balconies and wet floors while standing still, and never near an edge. In an occupied home, watch for people and doors that open."),
            ScanInstructionItem(icon: "figure.walk", title: "Prepare the room first", detail: "Open doors, move loose chairs and bags out of the way, and turn on every light. Dark corners and dark surfaces often come out with holes."),
            ScanInstructionItem(icon: "tortoise", title: "Turn slower for sharp photos", detail: "The app takes photos for the 3D tour while you scan. Turn and walk at a slow walking pace, slower than feels natural. When the app vibrates and says Hold still, stop for a moment until the note goes away. When the photos come out blurry, the app shows Turn slower for sharp photos. Fast pans also lose tracking, corners and door frames. The Pan speed ring under How to scan stays green at a good speed, turns orange near the limit and red when you turn or walk too fast."),
            ScanInstructionItem(icon: "thermometer.medium", title: "Watch the temperature icon", detail: "The icon under How to scan turns red when the phone gets hot, and a short note says what to do. Tap the icon to show or hide the note again."),
            ScanInstructionItem(icon: "arrow.up.to.line", title: "Tall ceilings: stand closer", detail: "The scanner reaches about 5 metres. In a room with a high ceiling, stand 1 to 2 metres from the wall and tilt the phone up, so the top of the wall and the ceiling are in range."),
            ScanInstructionItem(icon: "viewfinder", title: "See each surface from two sides", detail: "A wall, cabinet or shelf seen from one angle only has gaps behind and beside it, and comes out blurry in the 3D tour. Walk around tall furniture and scan it from top to bottom, then look at it again from a different spot."),
            ScanInstructionItem(icon: "exclamationmark.triangle", title: "Cover mirrors", detail: "Mirrors show a second room that does not exist. Tape paper over a mirror, or hang a towel over it, before you scan."),
            ScanInstructionItem(icon: "sun.max", title: "Open curtains and blinds", detail: "Push curtains fully to the side and roll blinds up, so the whole window frame is visible. A curtain in front of the glass can make the window come out wider or narrower than it really is."),
            ScanInstructionItem(icon: "ruler", title: "Large rooms: walk the walls slowly", detail: "Follow the walls and keep the phone pointed at them. If the app says the space is too large, save what you have. Then scan the rest as a separate room."),
            ScanInstructionItem(icon: "iphone", title: "Keep the app open while scanning", detail: "Stay in the app until you finish. A short trip to another app or a screenshot does not end the scan, but the phone has to find its place again, and the photos taken after it can sit slightly off in the 3D tour. When you come back, stand where you were, point the phone at the last part you scanned and move slowly until the lines come back. If the scan does stop, rooms already captured are kept and can be uploaded."),
        ]
        switch type {
        case .single:
            return shared + [
                ScanInstructionItem(icon: "building.2", title: "Set the floor", detail: "Tap Set floor at the top of the camera to note which floor the room is on."),
                ScanInstructionItem(icon: "square.grid.2x2", title: "Need one connected plan?", detail: "Rooms scanned here are not placed next to each other. Use Scan a whole unit instead."),
            ]
        case .multi:
            return shared + [
                ScanInstructionItem(icon: "building.2", title: "Set the floor when you change floors", detail: "Tap Set floor at the top of the camera. It applies to this room and the next ones, until you change it."),
                ScanInstructionItem(icon: "iphone", title: "Keep the app open while scanning", detail: "Stay in the app until you finish the room. A short trip to another app or a screenshot does not end the room, but the phone has to find its place again, and the photos taken after it can sit slightly off in the 3D tour. When you come back, stand where you were, point the phone at the last part you scanned and move slowly until the lines come back."),
                ScanInstructionItem(icon: "tray.and.arrow.down", title: "Interrupted? Saved rooms are kept", detail: "Start a whole unit scan again with the same property details. Then you can upload the saved rooms."),
            ]
        }
    }

    private var avoid: [ScanInstructionItem] {
        guard type == .multi else { return [] }
        return [
            ScanInstructionItem(icon: "xmark", title: "Don't tap Finish before the last room", detail: "Finish merges and uploads the unit. To add rooms later, use Continue this scan in History."),
            ScanInstructionItem(icon: "xmark", title: "Don't scan the same room twice", detail: "It can create overlapping rooms. To redo a room, remove it first with the retry arrow in the room list."),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(VuuroColor.handle)
                .frame(width: 36, height: 5)
                .padding(.top, 12)
                .padding(.bottom, 16)

            HStack {
                Text(LocalizedStringKey(sheetTitle))
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(VuuroColor.textPrimary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(VuuroColor.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(VuuroColor.overlayPill.opacity(0.12), in: Circle())
                }
                .accessibilityIdentifier("scanInstructions.close")
                .accessibilityLabel(Text("Close"))
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(LocalizedStringKey(heroTitle))
                            .font(.system(size: 24, weight: .bold))
                            .tracking(-0.5)
                            .foregroundStyle(VuuroColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(LocalizedStringKey(heroSubtitle))
                            .font(.system(size: 15))
                            .lineSpacing(4)
                            .foregroundStyle(VuuroColor.textSecondary)
                            .frame(maxWidth: 340, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)

                    sectionLabel("How it works")
                    card {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                            row(divider: index > 0) {
                                Text("\(index + 1)")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 26)
                                    .background(VuuroColor.accent, in: Circle())
                            } content: {
                                itemText(step)
                            }
                        }
                    }

                    sectionLabel("Tips")
                    card {
                        ForEach(Array(tips.enumerated()), id: \.offset) { index, tip in
                            row(divider: index > 0) {
                                Image(systemName: tip.icon)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(VuuroColor.textPrimary)
                                    .frame(width: 30, height: 30)
                                    .background(VuuroColor.bgInset, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            } content: {
                                itemText(tip)
                            }
                        }
                    }

                    if !avoid.isEmpty {
                        sectionLabel("Avoid")
                        card {
                            ForEach(Array(avoid.enumerated()), id: \.offset) { index, item in
                                row(divider: index > 0) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(VuuroColor.danger)
                                        .frame(width: 26, height: 26)
                                        .background(VuuroColor.dangerTint, in: Circle())
                                } content: {
                                    itemText(item)
                                }
                            }
                        }
                    }

                    Spacer().frame(height: 20)
                }
            }
            .scrollIndicators(.hidden)

            VStack(spacing: 0) {
                Divider()
                Button(action: onPrimary) {
                    Text(LocalizedStringKey(primaryLabel))
                }
                .accessibilityIdentifier("scanInstructions.primary")
                .buttonStyle(.vuuroPrimary)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .background(VuuroColor.bgApp)
        }
        .background(VuuroColor.bgApp)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(LocalizedStringKey(text))
            .font(.system(size: 12, weight: .bold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(VuuroColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(VuuroColor.bgCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: VuuroMetrics.cardShadowTightColor, radius: VuuroMetrics.cardShadowTightRadius, x: 0, y: 1)
        .shadow(color: VuuroMetrics.cardShadowColor, radius: VuuroMetrics.cardShadowRadius, x: 0, y: 4)
        .padding(.horizontal, 20)
    }

    private func row<Leading: View, Content: View>(
        divider: Bool,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            if divider {
                Rectangle()
                    .fill(VuuroColor.borderSoft)
                    .frame(height: 1)
                    .padding(.leading, 58)
                    .padding(.trailing, 16)
            }
            HStack(alignment: .top, spacing: 12) {
                leading()
                    .padding(.top, 1)
                content()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func itemText(_ item: ScanInstructionItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedStringKey(item.title))
                .font(.system(size: 15, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(VuuroColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(LocalizedStringKey(item.detail))
                .font(.system(size: 14))
                .lineSpacing(4)
                .foregroundStyle(VuuroColor.textSecondary)
                .frame(maxWidth: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum ScanSafetyReminder {
    static let key = "scanSafetyReminder.shown"
    static let showCount = 3
    static let text = "Look up often and watch your step while you scan."

    static func shouldShow(shown: Int) -> Bool {
        shown < showCount
    }

    @MainActor
    static func showIfNeeded() {
        let defaults = UserDefaults.standard
        let shown = defaults.integer(forKey: key)
        guard shouldShow(shown: shown) else { return }
        defaults.set(shown + 1, forKey: key)
        VuuroToast.shared.show(vuuroLocalized(text), duration: 5)
    }
}

extension View {
    func scanSafetyReminder() -> some View {
        onAppear { ScanSafetyReminder.showIfNeeded() }
    }
}

struct ScanMarkChip: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "flag")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(VuuroColor.accent)
                Text("Mark moment")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.4), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ScanHowToChip: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(VuuroColor.accent)
                Text("How to scan")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.4), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ScanHowToBanner: View {
    let type: ScanStartType
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VuuroColor.accent)
                    .frame(width: 30, height: 30)
                    .background(VuuroColor.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(type == .multi ? "How to scan a whole unit" : "How to scan a single room")
                        .font(.system(size: 14, weight: .bold))
                        .tracking(-0.2)
                        .foregroundStyle(VuuroColor.textPrimary)
                    Text(type == .multi ? "Steps, tips and what to avoid" : "Steps and tips")
                        .font(.system(size: 12))
                        .foregroundStyle(VuuroColor.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(VuuroColor.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VuuroColor.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(VuuroColor.accent.opacity(0.20), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
