import Foundation
import RoomPlan
import UIKit

enum RoomInterruption {
    static let returnGraceSeconds: TimeInterval = 5
    static let maxResumes = 2
    static let nothingKeptText = "The room scan stopped when the app was left and no walls were kept. Scan the room again."
    static let resumedText = "The scan goes on in the same room. Point the phone at the walls once more so every wall is back, then finish the room as usual."

    static func isInterruption(error: Error?, away: Bool, secondsSinceReturn: TimeInterval?) -> Bool {
        guard let error else { return false }
        if case RoomCaptureSession.CaptureError.exceedSceneSizeLimit = error { return false }
        if away { return true }
        if let secondsSinceReturn, secondsSinceReturn >= 0, secondsSinceReturn < returnGraceSeconds { return true }
        return false
    }

    static func floorAreaM2(corners: [SIMD2<Double>], width: Double, length: Double) -> Double {
        if corners.count >= 3 {
            var twice = 0.0
            for index in corners.indices {
                let a = corners[index]
                let b = corners[(index + 1) % corners.count]
                twice += a.x * b.y - b.x * a.y
            }
            let area = abs(twice) / 2
            if area > 0 { return area }
        }
        return max(width, 0) * max(length, 0)
    }

    static func floorAreaM2(_ room: CapturedRoom) -> Double {
        room.floors.reduce(0.0) { sum, floor in
            let corners = floor.polygonCorners.map { SIMD2<Double>(Double($0.x), Double($0.y)) }
            return sum + floorAreaM2(corners: corners, width: Double(floor.dimensions.x), length: Double(floor.dimensions.y))
        }
    }

    static func bestIndex(areas: [Double]) -> Int? {
        var best: Int?
        for (index, area) in areas.enumerated() where area.isFinite && area > 0 {
            if let current = best, areas[current] >= area { continue }
            best = index
        }
        return best
    }

    static func best(_ parts: [CapturedRoom]) -> CapturedRoom? {
        guard let last = parts.last else { return nil }
        return pick(last, parts: Array(parts.dropLast()))
    }

    static func pick(_ room: CapturedRoom, parts: [CapturedRoom]) -> CapturedRoom {
        guard !parts.isEmpty else { return room }
        let all = parts + [room]
        let areas = all.map { floorAreaM2($0) }
        let index = bestIndex(areas: areas) ?? all.count - 1
        DiagnosticsLog.shared.record("Room scanned in \(all.count) parts because the app was left, floor areas \(areas.map { String(format: "%.1f m²", $0) }.joined(separator: ", ")), kept part \(index + 1)", category: .state)
        return all[index]
    }
}

@MainActor
final class RoomInterruptionWatch {
    private(set) var away = false
    private var returnedAt: Date?
    private var tokens: [NSObjectProtocol] = []
    var onReturn: (() -> Void)?

    func begin() {
        away = UIApplication.shared.applicationState != .active
        returnedAt = nil
        guard tokens.isEmpty else { return }
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.away = true
                }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.away = false
                    self.returnedAt = Date()
                    self.onReturn?()
                }
            },
        ]
    }

    func end() {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        tokens = []
        away = false
        returnedAt = nil
    }

    func describe(error: Error?, now: Date = Date()) -> String {
        let since = returnedAt.map { String(format: "%.1f s", now.timeIntervalSince($0)) } ?? "not back yet"
        let state: String
        switch UIApplication.shared.applicationState {
        case .active: state = "active"
        case .inactive: state = "inactive"
        case .background: state = "background"
        @unknown default: state = "unknown"
        }
        return "error \(error.map { String(describing: $0) } ?? "none"), app away \(away), since return \(since), app state \(state)"
    }

    func endedByLeaving(error: Error?, now: Date = Date()) -> Bool {
        RoomInterruption.isInterruption(
            error: error,
            away: away || UIApplication.shared.applicationState != .active,
            secondsSinceReturn: returnedAt.map { now.timeIntervalSince($0) }
        )
    }
}
