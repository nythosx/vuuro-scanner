import Foundation

enum PhotoHoleFix: String, CaseIterable, Identifiable {
    case off
    case neighbour
    case neighbourThin
    case neighbourThinColour
    case computerLike

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "A. Off, as before"
        case .neighbour: return "B. Photo of a neighbour"
        case .neighbourThin: return "C. B and no thin strips"
        case .neighbourThinColour: return "D. C and colour fill"
        case .computerLike: return "E. Like the computer build"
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
        case .computerLike:
            return "A spot takes the photo of the spot next to it only where that photo still sees it, so nothing is stretched. Other spots get the colour of the spots around them, and bare floor the colour of the floor."
        }
    }

    var fillsFromNeighbours: Bool { self != .off && self != .computerLike }
    var removesSlivers: Bool { self == .neighbourThin || self == .neighbourThinColour || self == .computerLike }
    var fillsColour: Bool { self == .neighbourThinColour || self == .computerLike }
}

enum PhotoHoleFixSettings {
    static let key = "photoHoleFix"
    static let defaultMode = PhotoHoleFix.computerLike

    static func mode(_ raw: String?) -> PhotoHoleFix {
        raw.flatMap(PhotoHoleFix.init(rawValue:)) ?? defaultMode
    }

    static var current: PhotoHoleFix {
        mode(UserDefaults.standard.string(forKey: key))
    }
}
