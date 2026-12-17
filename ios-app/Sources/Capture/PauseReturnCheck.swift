import Foundation

struct PauseReturnCheck: Equatable {
    enum Warning: String, Equatable {
        case darker
        case brighter
        case farAway
    }

    static let darkerShare = 0.5
    static let brighterShare = 2.0
    static let lightHoldSeconds = 1.0
    static let farAfterSeconds = 15.0

    let pausedLight: Double?
    private(set) var changedFor: Warning?
    private(set) var changedSeconds = 0.0

    init(pausedLight: Double?) {
        if let pausedLight, pausedLight.isFinite, pausedLight > 0 {
            self.pausedLight = pausedLight
        } else {
            self.pausedLight = nil
        }
    }

    mutating func add(light: Double?, step: Double, elapsed: Double) -> Warning? {
        let now = lightChange(light)
        if now != changedFor {
            changedFor = now
            changedSeconds = 0
        }
        if now != nil {
            changedSeconds += step
        }
        if let changedFor, changedSeconds >= Self.lightHoldSeconds {
            return changedFor
        }
        return elapsed >= Self.farAfterSeconds ? .farAway : nil
    }

    private func lightChange(_ light: Double?) -> Warning? {
        guard let pausedLight, let light, light.isFinite, light >= 0 else { return nil }
        if light < pausedLight * Self.darkerShare {
            return .darker
        }
        if light > pausedLight * Self.brighterShare {
            return .brighter
        }
        return nil
    }
}
