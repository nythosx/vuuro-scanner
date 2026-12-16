import Foundation
import UIKit

struct ScanGapReport: Equatable, Sendable {
    enum Kind: String, Sendable {
        case floor, wall, wallTop, corner, ceiling, ceilingEdge, oneAngle, furnitureOneSide, lookUp, lookDown, dark
    }

    struct Gap: Equatable, Sendable {
        let kind: Kind
        let amount: Double
    }

    static let floorMinM2 = 0.25
    static let wallMinM = 0.5
    static let ceilingEdgeMinPercentMissing = 20.0
    static let oneAngleMinCells = 8
    static let oneAngleMinFraction = 0.3
    static let furnitureOneSideMinCells = 3

    let gaps: [Gap]
    let tall: Bool
    let floorPercent: Double?

    var isEmpty: Bool { gaps.isEmpty }

    var hasHoles: Bool {
        gaps.contains { gap in
            switch gap.kind {
            case .floor, .wall, .wallTop: return true
            case .corner, .ceiling, .ceilingEdge, .oneAngle, .furnitureOneSide, .lookUp, .lookDown, .dark: return false
            }
        }
    }

    init(gaps: [Gap], tall: Bool = false, floorPercent: Double? = nil) {
        self.gaps = gaps
        self.tall = tall
        self.floorPercent = floorPercent
    }

    init(_ snapshot: ScanCoverageSnapshot, roomIsDark: Bool) {
        var gaps: [Gap] = []
        if roomIsDark {
            gaps.append(Gap(kind: .dark, amount: 1))
        }
        if snapshot.floorMissingM2 >= Self.floorMinM2 {
            gaps.append(Gap(kind: .floor, amount: snapshot.floorMissingM2))
        }
        if !snapshot.wallStrips.isEmpty, snapshot.wallMissingM >= Self.wallMinM {
            gaps.append(Gap(kind: .wall, amount: snapshot.wallMissingM))
        }
        if snapshot.wallTopMissingM >= Self.wallMinM {
            gaps.append(Gap(kind: .wallTop, amount: snapshot.wallTopMissingM))
        }
        let unseenCorners = snapshot.corners.count - snapshot.cornersSeen
        if unseenCorners > 0 {
            gaps.append(Gap(kind: .corner, amount: Double(unseenCorners)))
        }
        if !snapshot.floor.isEmpty, !snapshot.ceilingSeen, !snapshot.tallWalls {
            gaps.append(Gap(kind: .ceiling, amount: 1))
        }
        if let percent = snapshot.ceilingEdgePercent, 100 - percent >= Self.ceilingEdgeMinPercentMissing {
            gaps.append(Gap(kind: .ceilingEdge, amount: 100 - percent))
        }
        let surfaces = snapshot.wall.union(snapshot.furniture).count
        let oneAngleShare = surfaces > 0 ? Double(snapshot.oneSided.count) / Double(surfaces) : 1
        if snapshot.oneSided.count >= Self.oneAngleMinCells, oneAngleShare >= Self.oneAngleMinFraction {
            gaps.append(Gap(kind: .oneAngle, amount: Double(snapshot.oneSided.count)))
        }
        let furnitureOneSided = snapshot.oneSided.intersection(snapshot.furniture).count
        if furnitureOneSided >= Self.furnitureOneSideMinCells {
            gaps.append(Gap(kind: .furnitureOneSide, amount: Double(furnitureOneSided)))
        }
        self.gaps = gaps
        tall = snapshot.tallWalls
        floorPercent = snapshot.measuredFloorPercent ?? snapshot.floorPercent
    }

    func adding(look: LookUpDownCheck) -> ScanGapReport {
        var added = gaps
        if !look.ceilingDone {
            added.removeAll { $0.kind == .ceiling }
            added.append(Gap(kind: .lookUp, amount: look.ceilingSeconds))
        }
        if !look.floorDone {
            added.append(Gap(kind: .lookDown, amount: look.floorSeconds))
        }
        return ScanGapReport(gaps: added, tall: tall, floorPercent: floorPercent)
    }

    func title(_ localize: (String) -> String) -> String {
        if gaps.contains(where: { $0.kind == .floor }), let percent = floorPercent {
            return String(format: localize("Only %lld%% of the floor is scanned"), Int(percent.rounded(.down)))
        }
        return localize("Some parts are missing")
    }

    func logLine() -> String {
        let percent = floorPercent.map { String(format: "floor %.0f%%", $0) } ?? "floor not measured"
        let parts = gaps.map { String(format: "%@ %.1f", $0.kind.rawValue, $0.amount) }
        return "\(percent), " + parts.joined(separator: ", ")
    }

    func lines(_ localize: (String) -> String) -> [String] {
        gaps.map { gap in
            switch gap.kind {
            case .dark:
                return localize("The room is dark. Turn on the lights.")
            case .floor:
                if let percent = floorPercent {
                    return String(format: localize("Floor: %.1f m² still missing, %lld%% scanned"), gap.amount, Int(percent.rounded(.down)))
                }
                return String(format: localize("Floor: %.1f m² still missing"), gap.amount)
            case .wall:
                return String(format: localize("Walls: %.1f m not seen"), gap.amount)
            case .wallTop:
                return String(format: localize(tall ? "Tops of walls: %.1f m not scanned yet. The room is tall: stand 1 to 2 m from the wall and point up" : "Tops of walls: %.1f m not scanned yet. Point up at them"), gap.amount)
            case .corner:
                return String(format: localize("Corners: %lld not seen"), Int(gap.amount))
            case .ceiling:
                return localize("Ceiling: point the phone up so it is scanned")
            case .ceilingEdge:
                return String(format: localize("Where walls meet the ceiling: %lld%% not seen"), Int(gap.amount.rounded()))
            case .oneAngle:
                return String(format: localize("Seen from one angle only: %lld spots. Look at them from another side"), Int(gap.amount))
            case .furnitureOneSide:
                return localize("Furniture seen from one side only. Walk around cabinets and tall furniture and scan them from top to bottom")
            case .lookUp:
                return localize("Ceiling: point the phone straight up and sweep it across the ceiling")
            case .lookDown:
                return localize("Floor: point the phone straight down and sweep it across the floor")
            }
        }
    }

    func message(_ localize: (String) -> String) -> String {
        ([localize("Going back now is easier than fixing it later:")] + lines(localize).map { "• " + $0 }).joined(separator: "\n")
    }
}

@MainActor
enum GapPromptTiming {
    static let alertCloseNanoseconds: UInt64 = 400_000_000
    static let pollNanoseconds: UInt64 = 50_000_000
    static let maxWaitNanoseconds: UInt64 = 4_000_000_000

    static func waitForAlertToClose() async {
        let started = ProcessInfo.processInfo.systemUptime
        let free = await waitUntilFree(isBusy: presentationIsBusy)
        let waitedMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        if !free {
            DiagnosticsLog.shared.record("Next prompt waited \(waitedMs) ms for the previous alert or sheet to close and goes on anyway", category: .error)
        } else if waitedMs > 1000 {
            DiagnosticsLog.shared.record("Next prompt waited \(waitedMs) ms for the previous alert or sheet to close", category: .state)
        }
    }

    static func waitUntilFree(isBusy: () -> Bool, minimum: UInt64 = alertCloseNanoseconds, maximum: UInt64 = maxWaitNanoseconds, poll: UInt64 = pollNanoseconds) async -> Bool {
        var waited: UInt64 = 0
        while waited < maximum {
            do {
                try await Task.sleep(nanoseconds: poll)
            } catch {
                return false
            }
            waited += poll
            if waited >= minimum, !isBusy() { return true }
        }
        return false
    }

    static func presentationIsBusy() -> Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                var controller = window.rootViewController?.presentedViewController
                while let current = controller {
                    if current is UIAlertController || current.isBeingPresented || current.isBeingDismissed { return true }
                    controller = current.presentedViewController
                }
            }
        }
        return false
    }
}
