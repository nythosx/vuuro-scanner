import SwiftUI

enum RoomNameChoice: Equatable {
    case type(String)
    case several([String])
    case custom(String)

    static let maxTypes = 4
    static let maxLength = 60

    static func from(selected: [String], text: String) -> RoomNameChoice? {
        let typed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
        if !typed.isEmpty { return .custom(typed) }
        let types = Array(selected.prefix(maxTypes))
        switch types.count {
        case 0: return nil
        case 1: return .type(types[0])
        default: return .several(types)
        }
    }

    static func joinedName(_ types: [String]) -> String {
        String(types.map { RoomTypeClassifier.displayName(for: $0) }.joined(separator: " + ").prefix(maxLength))
    }

    var confirmedValue: String {
        switch self {
        case .type(let type): return type
        case .several(let types): return Self.joinedName(types)
        case .custom(let name): return name
        }
    }

    var displayName: String {
        switch self {
        case .type(let type): return RoomTypeClassifier.displayName(for: type)
        case .several(let types): return Self.joinedName(types)
        case .custom(let name): return name
        }
    }

    var logText: String {
        switch self {
        case .type(let type): return "type \(type)"
        case .several(let types): return "several uses \(types.joined(separator: ", "))"
        case .custom(let name): return "typed name (\(name.count) characters)"
        }
    }

    static func initialSelection(confirmed: String?, guess: String?) -> [String] {
        if let confirmed, RoomTypeClassifier.allTypes.contains(confirmed) { return [confirmed] }
        if let confirmed, !confirmed.isEmpty {
            let parts = confirmed.components(separatedBy: " + ")
            let types = parts.compactMap { part in RoomTypeClassifier.allTypes.first { RoomTypeClassifier.displayName(for: $0) == part } }
            if types.count == parts.count, types.count > 1 { return types }
            return []
        }
        if let guess, RoomTypeClassifier.allTypes.contains(guess) { return [guess] }
        return []
    }
}

enum RoomNamePrompt {
    static func isNeeded(answered: Bool, confirmation: String?) -> Bool {
        !answered || confirmation == nil
    }
}

enum RoomNamingAction: Identifiable, Equatable {
    case save
    case finish(photos: Bool)

    var id: String {
        switch self {
        case .save: return "save"
        case .finish(let photos): return photos ? "finishPhotos" : "finish"
        }
    }
}

struct RoomNameSheet: View {
    let title: String
    let onSave: (RoomNameChoice) -> Void
    let onSkip: () -> Void

    @State private var selected: [String]
    @State private var text = ""

    init(title: String, initial: [String], onSave: @escaping (RoomNameChoice) -> Void, onSkip: @escaping () -> Void) {
        self.title = title
        self.onSave = onSave
        self.onSkip = onSkip
        _selected = State(initialValue: Array(initial.prefix(RoomNameChoice.maxTypes)))
    }

    private var choice: RoomNameChoice? {
        RoomNameChoice.from(selected: selected, text: text)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Tap more than one if this room is used for several things, for example Kitchen + Bedroom in a studio.")
                        .font(.subheadline)
                        .foregroundStyle(VuuroColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        ForEach(RoomTypeClassifier.allTypes, id: \.self) { type in
                            chip(type)
                        }
                    }
                    TextField("Or type a name, e.g. Studio", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("roomName.field")
                    if let choice {
                        Text(String(format: vuuroLocalized("Shown on the plan as %@"), choice.displayName))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(VuuroColor.textPrimary)
                            .accessibilityIdentifier("roomName.preview")
                    }
                }
                .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip", action: onSkip)
                        .accessibilityIdentifier("roomName.skip")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let choice { onSave(choice) }
                    }
                    .disabled(choice == nil)
                    .accessibilityIdentifier("roomName.save")
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func chip(_ type: String) -> some View {
        let isOn = selected.contains(type)
        let full = !isOn && selected.count >= RoomNameChoice.maxTypes
        return Button {
            if isOn {
                selected.removeAll { $0 == type }
            } else if !full {
                selected.append(type)
            }
        } label: {
            HStack(spacing: 6) {
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                }
                Text(RoomTypeClassifier.displayName(for: type))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isOn ? Color.white : VuuroColor.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(isOn ? VuuroColor.accent : VuuroColor.surfaceMuted, in: Capsule())
            .opacity(full ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(full)
        .accessibilityIdentifier("roomName.type.\(type)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
