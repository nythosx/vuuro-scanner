import Foundation

enum ModelQualitySettings {
    static let key = "modelQualityMode"
    static let defaultMode = Mode.computer

    enum Mode: String, CaseIterable, Identifiable {
        case phone
        case computer

        var id: String { rawValue }

        var title: String {
            switch self {
            case .phone: return "Standard, built on this phone"
            case .computer: return "High, built on a computer"
            }
        }

        var detail: String {
            switch self {
            case .phone: return "After Finish the phone also builds the 3D model and sends it to the web tour. This needs a lot of the phone and can slow it down. The floor plan and photos are uploaded first."
            case .computer: return "Recommended. After Finish the phone uploads the floor plan, the photos and the capture. The 3D model is built later on a computer, with sharper photos and a cleaner mesh."
            }
        }
    }

    static let floorPlanFirstKey = "floorPlanFirstDefaultsApplied"

    @discardableResult
    static func applyFloorPlanFirst(_ defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: floorPlanFirstKey) else { return false }
        let before = defaults.string(forKey: key) ?? "unset"
        defaults.set(defaultMode.rawValue, forKey: key)
        defaults.set(PhotoTourSettings.afterRoomDefault, forKey: PhotoTourSettings.afterRoomKey)
        defaults.set(true, forKey: floorPlanFirstKey)
        DiagnosticsLog.shared.record("Settings set once to floor plan first: 3D model \(defaultMode.rawValue) (was \(before)), tour photos on", category: .state)
        return true
    }

    static func mode(_ raw: String?) -> Mode {
        raw.flatMap(Mode.init(rawValue:)) ?? defaultMode
    }

    static func buildsOnPhone(_ raw: String?) -> Bool {
        mode(raw) == .phone
    }
}
