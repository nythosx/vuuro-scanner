import Foundation

struct ScanGapReport: Equatable, Sendable {
    enum Kind: String, Sendable {
        case floor, wall, wallTop, corner, ceiling, ceilingEdge, oneAngle, dark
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

    let gaps: [Gap]
    let tall: Bool

    var isEmpty: Bool { gaps.isEmpty }

    init(gaps: [Gap], tall: Bool = false) {
        self.gaps = gaps
        self.tall = tall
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
        self.gaps = gaps
        tall = snapshot.tallWalls
    }

    func lines(_ localize: (String) -> String) -> [String] {
        gaps.map { gap in
            switch gap.kind {
            case .dark:
                return localize("The room is dark. Turn on the lights.")
            case .floor:
                return String(format: localize("Floor: %.1f m² still missing"), gap.amount)
            case .wall:
                return String(format: localize("Walls: %.1f m not seen"), gap.amount)
            case .wallTop:
                return String(format: localize(tall ? "Tops of walls: %.1f m do not reach the ceiling. The room is tall: stand 1 to 2 m from the wall and point up" : "Tops of walls: %.1f m do not reach the ceiling. Point up at them"), gap.amount)
            case .corner:
                return String(format: localize("Corners: %lld not seen"), Int(gap.amount))
            case .ceiling:
                return localize("Ceiling: point the phone up so it is scanned")
            case .ceilingEdge:
                return String(format: localize("Where walls meet the ceiling: %lld%% not seen"), Int(gap.amount.rounded()))
            case .oneAngle:
                return String(format: localize("Seen from one angle only: %lld spots. Look at them from another side"), Int(gap.amount))
            }
        }
    }

    func message(_ localize: (String) -> String) -> String {
        ([localize("Going back now is easier than fixing it later:")] + lines(localize).map { "• " + $0 }).joined(separator: "\n")
    }
}
