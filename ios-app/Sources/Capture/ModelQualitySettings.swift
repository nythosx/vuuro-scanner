import Foundation

enum ModelQualitySettings {
    static let key = "modelQualityMode"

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
            case .phone: return "Can be extracted on the phone. After Finish the 3D model is built here and sent to the web tour."
            case .computer: return "Not recommended on the phone: it needs more memory and storage than a phone has. The phone only saves the capture; export the capture files and build the model on a computer for sharper photos and a cleaner mesh."
            }
        }
    }

    static func mode(_ raw: String?) -> Mode {
        raw.flatMap(Mode.init(rawValue:)) ?? .phone
    }

    static func buildsOnPhone(_ raw: String?) -> Bool {
        mode(raw) == .phone
    }
}
