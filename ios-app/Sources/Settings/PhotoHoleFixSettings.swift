import Foundation

enum PhotoHoleFix: String, CaseIterable, Identifiable {
    case off
    case neighbour
    case neighbourThin
    case neighbourThinColour

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "A. Off, as before"
        case .neighbour: return "B. Photo of a neighbour"
        case .neighbourThin: return "C. B and no thin strips"
        case .neighbourThinColour: return "D. C and colour fill"
        }
    }

    var sentence: String {
        switch self {
        case .off:
            return "No extra hole fixing, so the Photo view looks as it did before."
        case .neighbour:
            return "A spot that no photo sees clearly takes the photo of the spot next to it."
        case .neighbourThin:
            return "Like B, and long thin stretched triangles are left out so they do not smear."
        case .neighbourThinColour:
            return "Like C, and a spot that no photo reaches gets the colour of the spots around it instead of white."
        }
    }

    var fillsFromNeighbours: Bool { self != .off }
    var removesSlivers: Bool { self == .neighbourThin || self == .neighbourThinColour }
    var fillsColour: Bool { self == .neighbourThinColour }
}

enum PhotoHoleFixSettings {
    static let key = "photoHoleFix"
    static let defaultMode = PhotoHoleFix.neighbourThin

    static func mode(_ raw: String?) -> PhotoHoleFix {
        raw.flatMap(PhotoHoleFix.init(rawValue:)) ?? defaultMode
    }

    static var current: PhotoHoleFix {
        mode(UserDefaults.standard.string(forKey: key))
    }
}
