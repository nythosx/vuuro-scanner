import Foundation

struct SmallRoomCheck: Equatable {
    static let minAreaM2 = 2.0
    static let minSeconds = 20.0

    let areaM2: Double
    let seconds: Double

    var isSmall: Bool {
        areaM2 < Self.minAreaM2 || seconds < Self.minSeconds
    }

    static func check(areaM2: Double, seconds: Double?) -> SmallRoomCheck? {
        guard let seconds, seconds.isFinite, areaM2.isFinite else { return nil }
        let check = SmallRoomCheck(areaM2: max(0, areaM2), seconds: max(0, seconds))
        return check.isSmall ? check : nil
    }

    func message(_ localize: (String) -> String) -> String {
        String(format: localize("This room is only %.1f m² after %lld s of scanning. Keep it in the plan, or leave it out if it was started by mistake?"), areaM2, Int(seconds.rounded()))
    }

    func logLine() -> String {
        String(format: "%.1f m² after %.0f s", areaM2, seconds)
    }
}
